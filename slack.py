from slack_sdk import WebClient
from slack_sdk.errors import SlackApiError
import os
import requests
from dotenv import load_dotenv

load_dotenv(override=True)

def search_display_user(name):
	args = {"q": name}
	x=requests.get("https://flaron.halceon.dev/users/search",
						params = args, timeout=10)
	return x.json()

def handle_mention(client, id):
	response = client.users_info(user=id)
	return response

if __name__ == "__main__":
	client = WebClient(token=os.environ.get("SLACK_BOT_TOKEN"))
	response = search_display_user("stunt")
	print(handle_mention(client, response["data"][0]["id"]))