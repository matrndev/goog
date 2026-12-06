from slack_sdk import WebClient
from slack_sdk.errors import SlackApiError
import os
import requests
from dotenv import load_dotenv
from rapidfuzz import fuzz, process
from slack_bolt import App
from slack_bolt.adapter.socket_mode import SocketModeHandler

load_dotenv(override=True)
app = App(token=os.environ.get("SLACK_BOT_TOKEN"))

LOGS_CHANNEL_ID = "C0CPQ34R8MT"

action_categories = ["say", "search"]
search_categories = ["id", "tz", "is_admin"]
profile_search_categories = ["email", "real_name_normalized", "title", "pronouns", "status_text", "start_date", "huddle_state", "phone", "status_emoji"]

def get_channel_name(client, cid):
	response = client.conversations_info(channel=cid)
	return response["channel"]["name"]

def search_directory(client, target, category):
	try:
		user = search_display_user(target)
		if user:
			info = client.users_info(user=user["id"])
			if category in search_categories:
				return info["user"][category]
			elif category in profile_search_categories:
				return info["user"]["profile"][category]
			else:
				return None
	except Exception as e:
		return None

def get_allowed():
	try:
		with open("channel_ids.txt", "r") as f:
			return [l.strip() for l in f if l.strip() and l.strip() != LOGS_CHANNEL_ID]
	except FileNotFoundError:
		return []

def add_channel(cid):
	if cid == LOGS_CHANNEL_ID or cid in get_allowed():
		return False
	with open("channel_ids.txt", "a") as f:
		f.write(cid + 	"\n")
	return True

def remove_channel(cid):
	allowed = get_allowed()
	if cid not in allowed:
		return False
	with open("channel_ids.txt", "w") as f:
		for c in allowed:
			if c != cid:
				f.write(c + "\n")
	return True

@app.command("/goog-remove-channel")
def remove_channel_cmd(ack, respond, command, client):
	ack()
	cid, user = command["channel_id"], command["user_id"]
	if not is_channel_manager(client, cid, user):
		respond("Only channel managers can remove this channel.")
		return
	respond("Channel removed." if remove_channel(cid) else "This channel isn't on the list.")

def is_channel_manager(client, channel, user):
	# Grid only: needs an org-level token with admin.roles:read. "Rl0A" is the
	# Channel Manager role ID as far as I know, and I haven't verified the response shape.
	try:
		resp = client.admin_roles_listAssignments(role_ids=["Rl0A"], entity_ids=[channel])
		for a in resp.get("role_assignments", []):
			if user in a.get("users", []):
				return True
		return False
	except SlackApiError:
		pass
	# Fallback for non-Grid workspaces: channel creator or workspace admin/owner
	info = client.conversations_info(channel=channel)["channel"]
	u = client.users_info(user=user)["user"]
	return info.get("creator") == user or u.get("is_admin") or u.get("is_owner")

@app.command("/goog-add-channel")
def add_channel_cmd(ack, respond, command, client):
	ack()
	cid, user = command["channel_id"], command["user_id"]
	if not is_channel_manager(client, cid, user):
		respond("Only channel managers can add this channel.")
		return
	respond("Channel added." if add_channel(cid) else "Already on the list.")

@app.event("member_joined_channel")
def handle_member_joined_channel_events(body, logger):
	logger.info(body)

@app.event("message")
def ignore_message_events():
	# The app is subscribed to message events (including its own posts), but
	# doesn't act on them; this stops Bolt warning about each one.
	pass

def search_display_user(name):
	args = {"q": name}
	x=requests.get("https://flaron.halceon.dev/users/search",
						params = args, timeout=10)
	return determine_target(name, x.json())

def determine_target(name, json):
	all_names = []
	for person in json["data"]:
		all_names.append(person["display_name"])

	best_match = process.extractOne(name, all_names, scorer=fuzz.token_sort_ratio)
	return json["data"][best_match[2]]


def handle_mention(client, id):
	response = client.users_info(user=id)
	return response

def send_to_channel(client, text, channel_id=None, username="goog"):
	"""Post to channel_id (if given) and always to the logs channel."""
	if channel_id and channel_id != LOGS_CHANNEL_ID:
		client.chat_postMessage(channel=channel_id, text=text, username=username)
	client.chat_postMessage(channel=LOGS_CHANNEL_ID, text=text, username=username)


# if __name__ == "__main__":
# 	client = WebClient(token=os.environ.get("SLACK_BOT_TOKEN"))
# 	for item in search_categories:
# 		print(search_directory(client, "stunt", item))
