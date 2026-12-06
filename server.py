import json, logging, os, threading, time
from collections import deque
from functools import wraps
from pathlib import Path
from slack_sdk import WebClient
from slack_sdk.errors import SlackApiError
from dotenv import load_dotenv
from flask import Flask, abort, jsonify, render_template, request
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

app = Flask(__name__)
client = Client(SID, TOKEN)
validator = RequestValidator(TOKEN)
lock = threading.Lock()
calls = {}                      # CallSid -> {"to", "final": [str], "partial": str}
messages = deque(maxlen=200)    # committed messages, newest first


def twiml(r):
    return str(r), 200, {"Content-Type": "text/xml"}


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
            slack.send_to_channel(slcl, text, username="*" * (len(c["to"]) - 2) + c["to"][-2:])
            log.info("message (%s): %s %s", c["to"], text, note)


def wait_for_keys(r):
    """Gather one key; if nothing is pressed, loop forever until the caller hangs up."""
    r.append(Gather(input="dtmf", num_digits=1, finish_on_key="", timeout=30,
                    action=f"{BASE}/key", method="POST"))
    r.redirect(f"{BASE}/wait", method="POST")
    return r


@app.post("/incoming")
@twilio_only
def incoming():
    caller = request.form.get("From", "")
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
    sid = request.form.get("CallSid", "")
    with lock:
        calls[sid] = {"to": request.form.get("To", ""), "final": [], "partial": ""}
    r = VoiceResponse()
    r.say("Transcribing.")
    r.start().transcription(status_callback_url=f"{BASE}/transcript", language_code=LANG,
                            track="inbound_track", partial_results=True)
    return twiml(wait_for_keys(r))


@app.post("/wait")
@twilio_only
def wait():
    return twiml(wait_for_keys(VoiceResponse()))


@app.post("/key")
@twilio_only
def key():
    sid = request.form.get("CallSid", "")
    if request.form.get("Digits") == "#":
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
