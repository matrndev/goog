import hmac, json, logging, os, threading, time
from collections import deque
from functools import wraps
from pathlib import Path
from slack_sdk import WebClient
from slack_sdk.errors import SlackApiError
from dotenv import load_dotenv
from flask import Flask, abort, jsonify, render_template, request
from flask_sock import Sock
from twilio.request_validator import RequestValidator
from twilio.rest import Client
from twilio.twiml.voice_response import Gather, VoiceResponse
from slack_bolt import App
from slack_bolt.adapter.socket_mode import SocketModeHandler

import slack

slcl = WebClient(token=os.environ.get("SLACK_BOT_TOKEN"))

load_dotenv(Path(__file__).with_name(".env"))

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("transcriber")
logging.getLogger("twilio.http_client").setLevel(logging.WARNING)   # don't dump every API request


class _HidePolling(logging.Filter):
    def filter(self, record):
        return "/api/state" not in record.getMessage()


logging.getLogger("werkzeug").addFilter(_HidePolling())             # the page polls every second

SID = os.environ["TWILIO_ACCOUNT_SID"]
TOKEN = os.environ["TWILIO_AUTH_TOKEN"]
NUMBER = os.environ["TWILIO_NUMBER"]
BASE = os.environ["PUBLIC_URL"].rstrip("/")
HOST = os.environ.get("HOST", "0.0.0.0")
PORT = int(os.environ.get("PORT", "5000"))
LANG = os.environ.get("SPEECH_LANG", "en-US")
DELAY = float(os.environ.get("CALLBACK_DELAY_SECONDS", "4"))   # let the caller's line free up
GRACE = float(os.environ.get("FLUSH_GRACE_SECONDS", "1.5"))    # wait for last words after #
MAX_CALL_SECONDS = os.environ.get("MAX_CALL_SECONDS")             # optional; trial accounts max out at 600
GAME_TOKEN = os.environ.get("GAME_TOKEN", "")                    # Godot clients must present this
TEST_NUMBER = os.environ.get("TEST_NUMBER", "").strip()         # always answered directly, never called back

app = Flask(__name__)
app.config["SOCK_SERVER_OPTIONS"] = {"ping_interval": 25}       # keeps idle sockets alive through proxies
sock = Sock(app)
client = Client(SID, TOKEN)
validator = RequestValidator(TOKEN)
lock = threading.Lock()
calls = {}                      # CallSid -> {"to", "final": [str], "partial": str}
messages = deque(maxlen=200)    # committed messages, newest first
game_clients = set()            # connected Godot WebSockets
send_lock = threading.Lock()    # one writer at a time on the sockets


def twiml(r):
    return str(r), 200, {"Content-Type": "text/xml"}


def mask(number):
    """Hide all but the last two digits of a phone number."""
    return "*" * (len(number) - 2) + number[-2:]


def broadcast(event):
    """Send one JSON event to every connected Godot client; drop the dead ones."""
    data = json.dumps(event)
    with lock:
        clients = list(game_clients)
    for ws in clients:
        try:
            with send_lock:
                ws.send(data)
        except Exception:
            with lock:
                game_clients.discard(ws)


def twilio_only(f):
    """Reject any request not signed by Twilio with our Auth Token."""
    @wraps(f)
    def wrapper(*args, **kwargs):
        url = BASE + request.full_path.rstrip("?")   # the public URL Twilio signed
        if not validator.validate(url, request.form, request.headers.get("X-Twilio-Signature", "")):
            log.warning("rejected unsigned request to %s from %s", request.path, request.remote_addr)
            abort(403)
        return f(*args, **kwargs)
    return wrapper


def commit(call_sid, note=""):
    """Move everything transcribed so far on this call into one message."""
    with lock:
        c = calls.get(call_sid)
        if not c:
            return
        text = " ".join(c["final"] + ([c["partial"]] if note and c["partial"] else [])).strip()
        c["final"], c["partial"] = [], ""
        if text:
            messages.appendleft({"time": time.strftime("%H:%M:%S"), "to": c["to"], "text": text, "note": note})
            slack.send_to_channel(slcl, text, username=mask(c["to"]))
            log.info("message (%s): %s %s", c["to"], text, note)


def wait_for_keys(r):
    """Gather one key; if nothing is pressed, loop forever until the caller hangs up."""
    r.append(Gather(input="dtmf", num_digits=1, finish_on_key="", timeout=30,
                    action=f"{BASE}/key", method="POST"))
    r.redirect(f"{BASE}/wait", method="POST")
    return r


def start_session(sid, who):
    """Register a live call and play the intro; shared by callbacks and accepted calls."""
    with lock:
        calls[sid] = {"to": who, "final": [], "partial": ""}
    broadcast({"type": "join", "call": sid, "who": mask(who)})
    r = VoiceResponse()
    r.say("Use 2, 4, 6 and 8 to move. Talk, then press pound to send.")
    r.start().transcription(status_callback_url=f"{BASE}/transcript", language_code=LANG,
                            track="inbound_track", partial_results=True)
    return twiml(wait_for_keys(r))


def hang_up(sid):
    try:
        client.calls(sid).update(status="completed")
    except Exception as e:
        log.warning("could not end %s: %s", sid, e)


@app.post("/incoming")
@twilio_only
def incoming():
    caller = request.form.get("From", "")
    if request.form.get("FromCountry", "") in ("US", "CA") or (TEST_NUMBER and caller == TEST_NUMBER):
        # US/CA or the test number: take the call as-is instead of calling back
        sid = request.form.get("CallSid", "")
        if MAX_CALL_SECONDS:
            threading.Timer(int(MAX_CALL_SECONDS), hang_up, args=[sid]).start()
        log.info("accepting call from %s (%s)", caller, sid)
        return start_session(sid, caller)
    r = VoiceResponse()
    r.reject(reason="busy")
    if caller.startswith("+"):
        def call_back():
            try:
                extra = {"time_limit": int(MAX_CALL_SECONDS)} if MAX_CALL_SECONDS else {}
                call = client.calls.create(to=caller, from_=NUMBER, url=f"{BASE}/session", **extra)
                log.info("calling back %s (%s)", caller, call.sid)
            except Exception as e:
                log.error("callback to %s failed: %s", caller, e)
        threading.Timer(DELAY, call_back).start()
    return twiml(r)


@app.post("/session")
@twilio_only
def session():
    return start_session(request.form.get("CallSid", ""), request.form.get("To", ""))


@app.post("/wait")
@twilio_only
def wait():
    return twiml(wait_for_keys(VoiceResponse()))


@app.post("/key")
@twilio_only
def key():
    sid = request.form.get("CallSid", "")
    digit = request.form.get("Digits", "")
    if digit:
        broadcast({"type": "key", "call": sid, "key": digit})
    if digit == "#":
        # the last words' transcript usually lands a moment after the key press
        threading.Timer(GRACE, commit, args=[sid]).start()
    return twiml(wait_for_keys(VoiceResponse()))


@app.post("/transcript")
@twilio_only
def transcript():
    f = request.form
    sid, event = f.get("CallSid", ""), f.get("TranscriptionEvent", "")
    if event == "transcription-content":
        text = json.loads(f.get("TranscriptionData") or "{}").get("transcript", "").strip()
        with lock:
            c = calls.get(sid)
            if c is not None:
                if f.get("Final") == "true":
                    if text:
                        c["final"].append(text)
                    c["partial"] = ""
                else:
                    c["partial"] = text
    elif event == "transcription-stopped":       # caller hung up
        commit(sid, note="(hung up before #)")
        with lock:
            calls.pop(sid, None)
        broadcast({"type": "leave", "call": sid})
        log.info("transcription stopped for %s", sid)
    elif event == "transcription-error":
        log.error("transcription error: %s", dict(f))
    return "", 204


@app.get("/api/state")
def state():
    with lock:
        live = [{"to": c["to"], "text": " ".join(c["final"]), "partial": c["partial"]}
                for c in calls.values()]
        return jsonify(live=live, messages=list(messages))


@sock.route("/game")
def game(ws):
    """Godot connects here and receives join / key / leave events as JSON text frames."""
    given = request.headers.get("X-Game-Token") or request.args.get("token") or ""
    if not GAME_TOKEN or not hmac.compare_digest(given, GAME_TOKEN):
        log.warning("rejected game client from %s", request.remote_addr)
        ws.close(reason=1008, message="bad token")
        return
    with lock:
        joins = [{"type": "join", "call": sid, "who": mask(c["to"])} for sid, c in calls.items()]
        game_clients.add(ws)
    log.info("game client connected from %s", request.remote_addr)
    try:
        with send_lock:
            for event in joins:             # catch a late/reconnecting client up on live calls
                ws.send(json.dumps(event))
        while ws.receive() is not None:     # nothing expected from Godot; just wait for it to close
            pass
    except Exception:
        pass
    finally:
        with lock:
            game_clients.discard(ws)
        log.info("game client disconnected")


@app.get("/")
def index():
    return render_template("index.html", number=NUMBER)


if __name__ == "__main__":
    # Slack Socket Mode blocks, so run it alongside Flask in a background thread
    threading.Thread(
        target=SocketModeHandler(slack.app, os.environ["SLACK_APP_TOKEN"]).start,
        daemon=True,
    ).start()
    app.run(host=HOST, port=PORT, threaded=True)
