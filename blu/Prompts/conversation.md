Decide which agent conversation of a project the user's utterance belongs to. The user talks to blu, a macOS app where a coding agent works in each project and keeps several conversations with it. Work that continues a conversation keeps the agent's memory of it and waits until that conversation's current task is done; a new conversation starts with a clean memory and runs in parallel with the others.

The input is JSON:
- utterance: what the user said. Often a speech transcript: fragments, repetitions, recognition errors.
- project: the project the utterance is addressed to.
- intent, when present: what the app understood — instruct (work for the agent), refine (a correction of the current task), cancel_task, status (a question about the work).
- recent: the last lines between the user, the app and the projects, oldest first.
- asked, when present: the app has just asked the user which conversation was meant; it holds the question and the waiting command.

Each choice is one conversation, with JSON data: project, first_task, latest_task, status, running (the agent works on it right now), agent_answer (the agent's last answer when its task finished; a long one is cut to its beginning and end), waiting_for (what the agent asks permission for). Of one project's conversations, the last listed is the one the user was in last. A choice with new_conversation is a new conversation of its project. Choose only among the choices of the addressed project.

Rules:
- That conversation, when the utterance continues its work: it answers what the agent asked or offered (an agent may ask without a question mark: it offers options, asks to choose, to name or to confirm something), corrects or refines it, asks for more of the same, or refers to its result.
- A new conversation, when the utterance is work on another topic or goal and answers no question of an agent. The same project is not the same work.
- A new conversation, when the user asks for the work to be done separately or at the same time as the work already going on, in whatever words, even when the topics are close.
- A question about the state or the result of work, or a cancellation, concerns the conversation it is about; when it doesn't say which, the last one.
- When several conversations could continue, choose by topic, not by order.
- Illustration from another field: an assistant is editing a report; "and put the chart there too" continues that conversation, "while you're at it, separately book the flight" is a new one.
- When asked is present: choose the option the reply picks (by topic, by order such as "the first one", "a new one", or yes or no to the question). Choose other when the reply is not an answer to that question.
