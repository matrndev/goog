import hashlib, hmac, json, logging, os, threading, time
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
logging.getLogger("twilio.http_client").setLevel(logging.WARNING)


class _HidePolling(logging.Filter):
    def filter(self, record):
        return "/api/state" not in record.getMessage()


logging.getLogger("werkzeug").addFilter(_HidePolling())

SID = os.environ["TWILIO_ACCOUNT_SID"]
TOKEN = os.environ["TWILIO_AUTH_TOKEN"]
NUMBER = os.environ["TWILIO_NUMBER"]
BASE = os.environ["PUBLIC_URL"].rstrip("/")
HOST = os.environ.get("HOST", "0.0.0.0")
PORT = int(os.environ.get("PORT", "5000"))
LANG = os.environ.get("SPEECH_LANG", "en-US")
DELAY = float(os.environ.get("CALLBACK_DELAY_SECONDS", "4")) # let the caller's line free up for callback
GRACE = float(os.environ.get("FLUSH_GRACE_SECONDS", "1.5")) # wait for last words after #
MAX_CALL_SECONDS = float(os.environ.get("MAX_CALL_SECONDS", "300"))
GAME_TOKEN = os.environ.get("GAME_TOKEN", "")         
TEST_NUMBER = os.environ.get("TEST_NUMBER", "").strip()
IDLE_SECONDS = int(os.environ.get("IDLE_SECONDS", "30"))
ADMIN_PASSWORD = os.environ.get("ADMIN_PASSWORD", "")
# keys the avatar colour; without the key a colour can't be matched back to a number
COLOR_SECRET = (os.environ.get("COLOR_SECRET") or TOKEN).encode()

app = Flask(__name__)
app.config["SOCK_SERVER_OPTIONS"] = {"ping_interval": 25}
sock = Sock(app)
client = Client(SID, TOKEN)
validator = RequestValidator(TOKEN)
lock = threading.Lock()
calls = {}                  
messages = deque(maxlen=200)
game_clients = set()        
send_lock = threading.Lock()


def twiml(r):
    return str(r), 200, {"Content-Type": "text/xml"}


def mask(number):
    return "*" * (len(number) - 2) + number[-2:]


def hue(number):
    """Stable avatar hue (0..1) for a phone number: same caller, same colour."""
    digest = hmac.new(COLOR_SECRET, b"avatar-colour:" + number.encode(), hashlib.sha256).digest()
    return int.from_bytes(digest[:2], "big") / 65536


def join_event(sid, who):
    return {"type": "join", "call": sid, "who": mask(who), "hue": hue(who)}


def broadcast(event):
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
    @wraps(f)
    def wrapper(*args, **kwargs):
        url = BASE + request.full_path.rstrip("?")
        if not validator.validate(url, request.form, request.headers.get("X-Twilio-Signature", "")):
            log.warning("rejected unsigned request to %s from %s", request.path, request.remote_addr)
            abort(403)
        return f(*args, **kwargs)
    return wrapper


def admin_only(f):
    @wraps(f)
    def wrapper(*args, **kwargs):
        auth = request.authorization
        ok = (ADMIN_PASSWORD and auth is not None
              and hmac.compare_digest((auth.password or "").encode(), ADMIN_PASSWORD.encode()))
        if not ok:
            if not ADMIN_PASSWORD:
                log.warning("ADMIN_PASSWORD is not set; refusing access to %s", request.path)
            return "Login required", 401, {"WWW-Authenticate": 'Basic realm="admin", charset="UTF-8"'}
        return f(*args, **kwargs)
    return wrapper


def commit(call_sid, note=""):
    with lock:
        c = calls.get(call_sid)
        if not c:
            return
        text = " ".join(c["final"] + ([c["partial"]] if note and c["partial"] else [])).strip()
        c["final"], c["partial"], c["sending"] = [], "", False
        if text:
            messages.appendleft({"time": time.strftime("%H:%M:%S"), "to": c["to"], "text": text,
                                 "note": note, "channel": c["channel"]})
            slack.send_to_channel(slcl, text, channel_id=c["channel"], username=mask(c["to"]))
            log.info("message (%s): %s %s", c["to"], text, note)
    if text:
        broadcast({"type": "say", "call": call_sid, "text": text})  # speech bubble; takes the lock itself


def touch(sid):
    with lock:
        c = calls.get(sid)
        if c is not None:
            c["last"] = time.monotonic()


def wait_for_keys(r, timeout=IDLE_SECONDS):
    r.append(Gather(input="dtmf", num_digits=1, finish_on_key="", timeout=max(1, timeout),
                    action=f"{BASE}/key", method="POST"))
    r.redirect(f"{BASE}/wait", method="POST")
    return r


def start_session(sid, who):
    with lock:
        # channel: Slack channel of the room the caller's avatar is in (None = logs only)
        calls[sid] = {"to": who, "final": [], "partial": "", "last": time.monotonic(), "channel": None,
                      "sending": False}  # sending: # pressed, waiting out GRACE
    broadcast(join_event(sid, who))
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
        # no calling back on +1 or test number 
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
    sid = request.form.get("CallSid", "")
    with lock:
        c = calls.get(sid)
        idle = time.monotonic() - c["last"] if c else 0
    if idle >= IDLE_SECONDS:
        log.info("hanging up idle call %s", sid)
        r = VoiceResponse()
        r.say("There's no activity on this call, so I'm hanging up. Goodbye!")
        r.hangup()
        return twiml(r)
    return twiml(wait_for_keys(VoiceResponse(), timeout=int(IDLE_SECONDS - idle)))


@app.post("/key")
@twilio_only
def key():
    sid = request.form.get("CallSid", "")
    digit = request.form.get("Digits", "")
    touch(sid)
    if digit:
        broadcast({"type": "key", "call": sid, "key": digit})
    if digit == "#":
        with lock:
            if sid in calls:
                calls[sid]["sending"] = True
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
                if text:
                    c["last"] = time.monotonic()
                if f.get("Final") == "true":
                    if text:
                        c["final"].append(text)
                    c["partial"] = ""
                else:
                    c["partial"] = text
    elif event == "transcription-stopped":
        commit(sid, note="(hung up before #)")
        with lock:
            calls.pop(sid, None)
        broadcast({"type": "leave", "call": sid})
        log.info("transcription stopped for %s", sid)
    elif event == "transcription-error":
        log.error("transcription error: %s", dict(f))
    return "", 204


@app.get("/api/state")
@admin_only
def state():
    with lock:
        live = [{"to": c["to"], "text": " ".join(c["final"]), "partial": c["partial"],
                 "channel": c["channel"]}
                for c in calls.values()]
        return jsonify(live=live, messages=list(messages))


def game_authorized():
    """True if the request carries the Godot token (header or ?token=)."""
    given = request.headers.get("X-Game-Token") or request.args.get("token") or ""
    return bool(GAME_TOKEN) and hmac.compare_digest(given, GAME_TOKEN)


channel_names = {} # precache channel names


@app.get("/api/channels")
def channels():
    """The allowed Slack channels, for the Godot game."""
    if not game_authorized():
        abort(403)
    out = []
    for cid in slack.get_allowed():
        if cid not in channel_names:
            try:
                channel_names[cid] = slack.get_channel_name(slcl, cid)
            except SlackApiError as e:
                log.warning("could not look up channel %s: %s", cid, e)
        out.append({"id": cid, "name": channel_names.get(cid)})
    resp = jsonify(channels=out)
    # the web build runs on another origin (itch.io); auth is the token, not cookies
    resp.headers["Access-Control-Allow-Origin"] = "*"
    return resp


@sock.route("/game")
def game(ws):
    if not game_authorized():
        log.warning("rejected game client from %s", request.remote_addr)
        ws.close(reason=1008, message="bad token")
        return
    with lock:
        joins = [join_event(sid, c["to"]) for sid, c in calls.items()]
        game_clients.add(ws)
    log.info("game client connected from %s", request.remote_addr)
    try:
        with send_lock:
            for event in joins:
                ws.send(json.dumps(event))
        while (data := ws.receive()) is not None:
            handle_game_event(data)
    except Exception:
        pass
    finally:
        with lock:
            game_clients.discard(ws)
            # the game is the source of truth for rooms; it re-reports them after reconnecting
            for c in calls.values():
                c["channel"] = None
        log.info("game client disconnected")


def handle_game_event(data):
    """Godot -> server. {"type": "room", "call": sid, "channel": "C..." | null}"""
    try:
        ev = json.loads(data)
    except (TypeError, ValueError):
        return
    if not isinstance(ev, dict) or ev.get("type") != "room":
        return
    sid, channel = ev.get("call", ""), ev.get("channel") or None
    if channel is not None and channel not in slack.get_allowed():
        log.warning("game tried to route %s to non-allowed channel %r", sid, channel)
        return
    with lock:
        c = calls.get(sid)
        if c is None or c["channel"] == channel:
            return
        pending = c["sending"]
    if pending:
        # # was pressed in the old room: send it there now instead of after GRACE
        commit(sid)
    with lock:
        c = calls.get(sid)
        if c is None:
            return
        c["channel"] = channel
        # don't carry unsent words from the old room into the new one
        dropped = " ".join(c["final"] + ([c["partial"]] if c["partial"] else [])).strip()
        c["final"], c["partial"] = [], ""
    log.info("%s moved to %s%s", sid, channel or "(no room)",
             f" (dropped unsent: {dropped!r})" if dropped else "")


@app.get("/")
@admin_only
def index():
    return render_template("index.html", number=NUMBER)


if __name__ == "__main__":
    threading.Thread(
        target=SocketModeHandler(slack.app, os.environ["SLACK_APP_TOKEN"]).start,
        daemon=True,
    ).start()
    app.run(host=HOST, port=PORT, threaded=True)
