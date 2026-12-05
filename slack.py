from Cython.Shadow import returns
from slack_sdk import WebClient
from slack_sdk.errors import SlackApiError
import os
import requests
from dotenv import load_dotenv
from rapidfuzz import fuzz, process

load_dotenv(override=True)

action_categories = ["say", "search"]
search_categories = ["email", "real_name_normalized", "id", "tz", "is_admin", "title", "pronouns", "status_text", "start_date", "huddle_state", "phone"]

def search_display_user(name):
	args = {"q": name}
	x=requests.get("https://flaron.halceon.dev/users/search",
						params = args, timeout=10)
	print(x.text)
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

def send_to_channel(client, text, username="goog"):
	client.chat_postMessage(channel="C0AV9NMSN9L", text=text, username=username)


# if __name__ == "__main__":
# 	client = WebClient(token=os.environ.get("SLACK_BOT_TOKEN"))
# 	response = search_display_user("stunt")
# 	print(response)
# 	print(handle_mention(client, response["id"]))
# 	send_to_channel(client, "hello children")
