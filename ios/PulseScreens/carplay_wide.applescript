-- CI only: fills in the simulator's CarPlay options sheet for a wide car screen
tell application "System Events" to tell process "Simulator"
	set w to front window
	if (count of sheets of w) > 0 then set w to sheet 1 of w
	set f to text fields of w
	log (count of f)
	repeat with t in f
		log (value of t as text)
	end repeat
	set vals to {"1920", "720", "3"}
	repeat with i from 1 to 3
		if i > (count of f) then exit repeat
		set t to item i of f
		set focused of t to true
		set value of t to item i of vals
		key code 48
	end repeat
	try
		set value of combo box 1 of w to "3"
	end try
	delay 1
	click button "Run" of w
end tell
