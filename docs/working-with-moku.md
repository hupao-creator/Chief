# Work with Chief

## Send a request

From **Overview**, click Chief's eyes or press **⌘⇧B** to open **Type a message…**. The bar widens around its center, and the input and its buttons appear in place. If a reply or **Thread started** notice is showing, its text fades as the bar fits the input box. You can start typing as the bar opens. The cursor shows where your text will go. Press the shortcut again to fold the bar. Ask a question, describe a task for Chief to assign, or ask it to find work you already started. Say what you want back and which materials to use.

Typing or pressing Delete in the open bar plays a keyboard click when your Mac has the matching Apple sounds and interface sound effects are enabled. To silence the clicks, turn off **Play user interface sound effects** in **System Settings → Sound**. Pasting text is quiet. Choosing an input method candidate adds no extra click. You can still type normally on Macs where the sounds are unavailable.

In a task conversation, the same input box shows the agent's icon and sends to that conversation. In a Super Thread, open a source conversation in **Related executions** before sending a follow-up. [Agent conversations](task-conversations.md) · [Super Threads](reports-tags-and-changes.md#see-the-work-behind-a-super-thread)

The button at the right of the input box shows **Send** when your message is ready, even while Chief is working. Click it or press **Return** to send. If Vim navigation is enabled, press **⌘Return** instead. If a length message appears, shorten your text or split it across messages. Chief keeps your draft available to edit. When you send from the compact input, the bar folds back around Chief’s eyes. It expands again when Chief shows a reply or task update. When Chief is idle, an empty or whitespace-only draft leaves **Send** disabled. A ready file or a selected folder can be sent on its own.

You can send your request while a task agent’s model list is unavailable. Chief can use the choices that agent last reported. If the agent rejects a model when the task starts, Chief receives the error and can choose how to continue.

If you have a saved task role, ask for it by its purpose. For example, say “Use my code review role to check the settings changes in my Calendar project.” Chief can also choose a role based on its **When to use** description. [Set up task roles and allowed models](settings.md#choose-models-and-roles-for-tasks)

When you ask what happened in an earlier task, Chief can consult that conversation. If a Codex lookup stops producing answer text for 30 seconds, Chief can try once more using the saved conversation. In a long conversation, this retry can miss earlier details. The two attempts share a 90-second limit. If it times out, Chief can continue with the information it already has. You can also open the task’s card to read its replies yourself.

When Chief's input is at the bottom of Overview, click outside it or press **Esc** to close it. Your unsent draft is there when you reopen the box. [Use Chief Bar for text, voice and chat](chief-bar-and-tags.md)

When the bar is folded, watch the three dots beneath it while Chief thinks or uses a tool. They brighten in turn, lift off and circle the bar once as Chief’s eyes follow. The dots settle back into a row and Chief briefly squints before the sequence repeats. Switching tools keeps the rhythm. The dots fade out when the work ends.

If Chief itself is waiting for permission or an answer, the run stays paused. To end it, hover over the folded bar in **Overview** and click **Stop Chief**. For a request from a task agent, open that task’s conversation to respond. [Agent conversations](task-conversations.md)

## Check account usage

From **Overview**, click Chief’s eyes and ask, “How much Antigravity quota do I have left, and when does it reset?” Chief checks the account signed in to `agy` on your Mac. Its reply can give you the percentage remaining for each model group’s five-hour or weekly allowance and the reset time when available. Ask again for a fresh reading, including after you switch accounts in Antigravity.

This check requires Antigravity CLI 1.5.22 or later. To update, run `agy update` in Terminal. If Chief still can’t read your quota, check your sign-in in `agy`, then run `agy usage` in Terminal to see which allowances your account shows. [Antigravity model quotas](https://antigravity.google/docs/cli/commands/usage/)

To check your OpenCode account, ask Chief how much of your Go subscription is left or how much prepaid credit you have in Zen. You can keep your usual default model. For Zen, run `/connect` in OpenCode and choose your Console workspace in the browser. Chief can report the workspace's prepaid balance even if you have no Go subscription. With only an API key, Chief leaves the Zen balance unknown. [Connect OpenCode to a workspace](https://opencode.ai/docs/console/workspaces/#connect-opencode)

After you switch accounts in OpenCode, Chief checks the new account on your next message. If the reading is still pending, ask again after the refresh finishes.

When you ask about Claude Code usage, Chief counts the cost it can attribute to each new run, including follow-ups in a saved conversation. A run can have token counts without a dollar amount if Claude provides too little information to calculate its cost.

To compare Codex usage across a reset, ask Chief how many tokens it recorded for each model in the current and previous periods. A late usage report can update the previous period’s total. The account’s remaining quota comes from Codex.

## Point Chief to the right files

Tell Chief what you want it to do in your project folder. You can select the folder with **+** or type its full path. You can type or paste `@` as part of your message.

Click **+** just to the right of Chief's eyes to open the file chooser. It starts on your Mac's desktop each time. Select a folder to give Chief its path. You can Command-click to select several files and folders together. The input box expands to show your first selection above the text. Additional selections appear in the same row. Click **Cancel** to keep your draft as it is. You can also drop files into the input box.

If two folder names differ only by a space at the end, use the chooser to select the one you want. The task keeps that exact path when it runs in the selected folder.

To browse the connected host, Control-click **+** and choose **Choose host files** to attach files or **Choose a host directory** to reference a folder.

When you send from Overview, Chief uses the current folder even when you’re viewing one of its tags, **Running**, or **Unread**. A folder you select with **+** or **Choose a host directory** takes priority. To find a running task in a project folder, select the folder in Overview and click ⏳ **Running** in the left column. Once Tag Agent assigns the task its first tag, Overview opens that tag.

Click an image thumbnail to preview it, or click **×** on a file or folder to remove it. Wait for the files to finish preparing, then click **Send**. You can attach up to 20 files per message. Size limits apply, and the agent running Chief determines which attachment types it can use. If you want Chief to delegate work on a file, say which file the agent should use in your request.

## Send the same follow-up to several tasks

In Chief's input box, name the existing tasks and give the instruction each agent should receive. For example, “Tell both the settings review and the onboarding review to check keyboard navigation.”

Open each task’s card in Overview to see the follow-up in its conversation. A finished task can start a new run. If a task is waiting for an answer or approval, respond in that conversation, then ask Chief to retry that task. The other tasks can receive the follow-up even if one is blocked.

## Remove a finished task’s worktree

From Overview, tell Chief which task’s worktree to remove. For example, “Remove the worktree for the finished settings review in my Calendar project.” Chief uses the task to identify the checkout it created.

If Chief quits while creating a task and the task never appears, the folder it created can still contain your work. Asking again for the same worktree name creates a separate folder, such as `review-2`. Your edits stay in the original folder.

Finish any foreground and background work first. Create a branch or tag at any task commits you want to keep. Leave the checkout in its original detached HEAD state and move out any files you want to keep, including ignored files. A locked checkout or one shared with another task must stay in place. If Chief reports a reason it kept the worktree, resolve it before asking again.

Chief also keeps the worktree if it cannot verify the files or find a saved branch or tag for a recoverable commit. If Git has already unregistered the worktree and Chief reports files left behind, inspect the folder it names. Move the remaining folder somewhere safe, then ask Chief to finish removing the same task’s worktree. If the checkout folder is gone but Chief says Git still lists it, resolve any reported permission issue and ask Chief to finish removing that same task’s worktree. You can also retry the same task after a recording failure.

After a successful removal, the checkout folder is gone. The task conversation stays in its original project, and its saved commits and branches remain in Git. Start a new task if you want an agent to do more work there.

## Find Chief's replies

In Overview, right-click Chief Bar to open your conversation above the input. Chief Bar keeps its charcoal surface as it expands, even when your Mac uses Light. You can also Control-click or use your trackpad’s secondary click. If you already have a draft open, right-click the bar beside the text to see the conversation and keep typing. As you scroll, your messages stay blue on the right and Chief’s replies stay gray on the left. Look for the date and time in a small dark label above each exchange. To see when an individual message was sent, hold the pointer over its bubble.

Click a capsule with a globe icon in your message, Chief’s reply, or the compact bar to open the web link in your default browser. Look for the same dark capsule in both conversation bubbles. It shows the web address or the label you give it with Markdown, as in `[Project site](https://example.com)`. Hover over the link to see its address. Drag across the message to select text and links together.

While Chief is working, a small gray bubble with three dots appears on the left below the latest message. The dots rise in turn. The bubble disappears when Chief finishes, stops, or encounters an error.

The panel opens with the end of the latest message in view above your draft, even on your first visit. A larger gap marks a change of speaker. A short exchange fits in a compact panel. Longer conversations can fill most of a small window, with the input at the bottom. Scroll up above the input to read earlier messages. Your place stays put as new replies arrive while you’re reading further up. At the top of a page, **Earlier messages** takes you further back. **Newer messages** at the bottom takes you forward.

Use the input at the bottom to reply. A draft you started in the compact bar is already there. Click **Send** or use the same send shortcut as the compact bar. Your message appears on the right as soon as you send it, and the panel stays open for Chief’s reply. You can also send from the compact bar and right-click it to see your message while Chief is working. You can switch folders and tags while the panel is open. Press **Esc** or click an empty part of Overview to close the panel and keep your draft.

Use **⌘Z** to undo typing in the current draft and **⇧⌘Z** to redo it. If a send is rejected while you are typing in the same box, the earlier message returns above your draft. Press **⌘Z** to remove the newer text or **⇧⌘Z** to put it back.

You can revisit these messages after restarting Chief in the same profile, including saved exchanges with a previous coordinating agent. A message can be recovered as long as Chief still has its conversation record. When you change the coordinating agent, you can ask a follow-up such as “Which task did you start for me?” The new agent receives a limited amount of recent conversation and dispatch history. Attach a file again if the new agent needs to read it. Clearing the history removes those exchanges. Messages you sent directly to a task stay in that task’s conversation.

- **Replies.** When Chief assigns your request, look here for what it handed off. Check back for the result or anything Chief needs from you. Chief shows a short reply on the compact bar for 30 seconds. The bar grows to about six lines. If a reply extends below the visible area, scroll inside the bar to read the rest. You can select the text or click a link to open the run with the details. Right-click the bar to read the full saved reply.
- **When Chief cannot finish.** The compact bar shows the reason. You can also read it in the left-hand reply below your request in the conversation. If Chief asks you to change its host or model, do that in Settings first. Click **Resend** to the right of the reason in either bubble to send the original request with its attachments. **Resent** means Chief accepted the request again. Your draft stays in the input box. Earlier failures remain in the conversation, including after a restart. Resend is available for saved requests in the current Chief session while Chief is idle.
- **Starting a task.** While the compact Chief Bar shows **Dispatching task**, you can see the target agent and its requested model or thinking setting when supplied. When the agent accepts the task, a highlight sweeps from left to right to reveal **Thread started**. The glow along the edges fades as the highlight passes. With Reduce Motion on, a brief outline marks acceptance. **Thread created** means the thread exists and delivery is still unconfirmed. **Dispatch failed** means the handoff failed. Open the task card in Overview to follow a started task.
- **Links to a run.** Click the capsule with the arrow in the compact reply or in your conversation with Chief. The capsule shows Chief’s label or the task name. Each link opens the run it names, even if the agent has since started another. If the task belongs to one Super Thread, the run opens beside that report. Otherwise it opens in the task conversation. Both readers start at the top of the run. Click **×** or press **⌘K** to return to Overview. If the run is unavailable, you can still read the original message in your conversation with Chief.

## Stop Chief or a delegated task

To stop Chief's current response, hover over its eyes at the bottom of Overview and click the square **Stop Chief** button on the right. With the input box open, **Stop Chief** appears in the same spot whenever the draft cannot be sent. If you want to stop Chief while keeping a ready draft, fold the bar with **⌘⇧B**, then hover over the eyes. To stop one or more delegated tasks, name them in a message to Chief. Chief tries each request separately. You can also stop a task yourself from its conversation. [Stop a run](task-conversations.md#respond-to-a-request-or-stop-a-run)

If a message fails to send, review the error and the text in the input box before retrying. If Chief is still checking the previous send, wait for confirmation or use **Check previous receipt** if shown. Open any task card Chief already created to see what happened.

[Back to the product guide](README.md)
