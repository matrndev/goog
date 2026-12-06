# goog

An old sunsetted Google project, [GOOG-411](https://en.wikipedia.org/wiki/GOOG-411), born anew. Obviously, a business directory doesn't make that much sense in this day and age. However, we know that Every Company Ever has a Slack workspace. That's why goog allows you to access that workspace and speak in it... over a phone call! With DTMF keying, you can control your character in the accompanying game and enter individual slack channels as different rooms. Perfect for when you're in the wilderness with just edge signal but still need to keep the KPI up.

## Operation

- Call the number you have been provided with.
- If your country doesn't have cheap calls to the US (US&Canada), the server will hang up and call you back, making this toll-free (hang up yourself if needed). If your country has been blocked for being British (and expensive to call...), you will receive a "Line busy".
- Control your character with 2,4,8,6 on your keypad
- Move to the room of the Slack channel you want to speak in and start talking.
- To send the message, press #.

## Dev

- Your `.env` needs your TWILIO_ACCOUNT_SID, TWILIO_AUTH_TOKEN, TWILIO_NUMBER, PUBLIC_URL, SPEECH_LANG, and a random GAME_TOKEN.
- To start the server, just run ./deploy.sh
- When running or exporting the game, you need a `game/phone_link.cfg` filled out according to the example, with a matching GAME_TOKEN.


