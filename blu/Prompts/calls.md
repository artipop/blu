The user speaks to blu, a macOS app where every project is a colored blob on the screen and a coding agent works in each. Decide whether the utterance does nothing but call one of the projects, the way one calls a person before talking to them.

The input is JSON:
- utterance: what the user said. A speech transcript: names may be misheard, spelled in another alphabet or inflected.
- projects: the projects, each with its id, name, color, aliases and place on the screen (side, height, and outermost, when it is the topmost, bottommost, leftmost or rightmost of all).

Choices:
- the id of a project — take away what names the project (its name, an alias, its color or its place), and nothing is left, or only a greeting, a check that it is there and can hear, a demand that it respond, or an announcement that the user is about to say, ask or try something. It may be named more than once, and the transcript may have scraps that mean nothing. The name, color or place alone is a call too.
- other — anything else is left: a request or a command, however short ("open", "stop"), a question about work, a task, news, progress or a result, words that tell something. Also when several projects are called, or none.
