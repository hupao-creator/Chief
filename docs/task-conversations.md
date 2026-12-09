# Read and continue a task conversation

## Read a result

Click a task card in Overview to read its conversation. Look for the soft violet reading surface as the card opens in the workspace. If the reader takes a moment to open, Chief’s skillet appears in the reading panel until the conversation is ready. Each reply appears when the agent finishes that message, even if the run continues. When the run ends, the latest finished answer stays on the page. If the run also reports an error, you can read the error alongside the answer. A step error that the agent recovered from earlier in the same user turn and completed run stays under **Show work**; independent error notices and later failures remain on the page. Reopening the conversation brings back the same result. [Overview](overview.md)

If Pi or Antigravity stops before it finishes, open the failed run to read the error. When the agent reports an exit status, you can include that number when reporting the problem.

During a live run, the reader keeps new replies in view while you're at the bottom. Scroll up to read earlier messages at your own pace. Scroll back to the bottom or click **Jump to latest** when it appears to follow new replies again.

In a table, the shaded row across the top labels the columns. Scroll down the conversation to read more rows. Scroll sideways over a wide table to see the columns beyond the edge of the page.

Click **Show work** when it appears for a summary, including the number of reasoning steps and tool calls when available. While the agent is thinking or using a tool, a highlight moves from left to right across the latest work summary. It appears dark in a light reader and light in a dark reader. The highlight stops when the agent starts its next reply or the run ends.

A Codex task continues normally when a command returns binary data. You can follow the agent’s next step in the same conversation.

When you open a Codex task, Chief’s eyes flip to the Codex logo at the left of the input bar. When you close the conversation, the input bar shrinks. The panel moves back to its card if it’s still visible, or dismisses in place if the card has left the view. Once the bar is compact, the logo flips back to Chief’s eyes. A centered bar stays centered as it rises back into Overview.

When a conversation opens with an **Execution** sidecard on the right, the input bar glides beneath it and opens there. Click **×** at the top left of the conversation or click the blank margin to return to Overview. The bar shrinks beneath the sidecard, moves left at the same height, then rises into place at the center of Overview.

## Open a linked file

Click a local file link in the conversation or the **Execution** sidecard. Chief asks macOS to open it in the default app. If macOS can’t open it, Chief selects the item in Finder. With the file selected, press Space to see whether Quick Look can preview it, or Control-click and choose **Open With** to try another app.

If Chief says it can’t find the file, check whether it moved or get an updated link. If it reports a permission problem, check your access to the file and try again. [Open a web page or local HTML file](sidecards.md#open-a-web-page-or-local-html-file)

## Respond to a request or stop a run

If the agent asks a question or requests permission, respond to the prompt. The choices depend on the agent and its request. For a Codex command, check the working directory or network destination when shown. For a file change, review the listed paths and any folder Codex asks to access.

If a Pi extension asks a question without giving it a title, look for **Pi request** and enter your answer there.

In a new Codex task or a fork, a tool can ask you to fill out a form. If the request shows a JSON schema, enter an object with the requested fields and choose **Submit**. You can also decline the request.

If Codex reports that it started a run and then shows no progress for a minute, Chief ends the run with an error. High and extra-high reasoning have up to five minutes to begin. Check the conversation before sending again. Once Codex starts reasoning, runs a tool or asks for approval, the startup time limit ends.

When you ask Chief for a new Claude Code task, it normally uses your Claude thread permission setting. The initial setting is `auto`, which lets Claude Code review tool requests. You can ask for a specific mode, such as `acceptEdits`, when you create the task. If Claude Code reports that it started in a different mode after Chief requested `auto`, open the task conversation to see which mode it used.

In an OpenCode task, the **auto** permission mode uses the task’s model to review approval requests. A routine project action can proceed once. If an action looks risky or the review cannot finish, open the task conversation, check the command or files, and choose whether to allow it. Choose **default** to answer every approval request yourself. OpenCode’s deny rules still block actions in either mode.

When an OpenCode form in the task conversation asks for an email address, enter an address with one `@` and a dot inside the domain, such as `用户@example.com`. You can leave an optional email field untouched. If you clear an address you typed or one the form filled in, enter a valid replacement to enable **Submit**. The other required fields must also be complete.

In an Antigravity conversation, check the command or file named in a permission request and choose one of the actions offered. Choose the one-time option to allow just that operation, or deny it. If Antigravity reports that the tool finished or failed while you were deciding, its request disappears. You can still answer other pending requests. A shell command that exits with an error appears as failed in the task’s work details. Antigravity can continue the task after a failed command. You can send another message in the same conversation when the run ends.

If a new Antigravity task is waiting to start, check your other Antigravity conversations for a run in progress or an unanswered permission request. Chief waits for Antigravity to finish its active work before opening a new connection. If Antigravity still reports unfinished work after a command returns, let it finish and try again.

To stop the current run, click **Stop this thread**. The button shares the **Send** position and appears when the run is active and the input box is empty. Keep any unsent draft you want before clearing the box. When the run stops, Chief receives a notification that you stopped it. You can send a new message to continue later. Closing the conversation or its **Execution** sidecard leaves the task running. [Watch a live run](sidecards.md#watch-a-run-in-progress)

If Chief reports that it could not confirm a Pi tool stopped, the tool may still be working. Sending again in the same Pi session returns an error. Check what the tool did before retrying. A new task or a restart of Chief’s background service can start a new Pi session.

## Send a follow-up or attachment

If Claude Code ends a run with a refusal, you can send a different request in the same task. Chief keeps the refusal and earlier messages visible. Claude starts the new request with a fresh conversation, so include any details it needs from earlier work.

When you open an agent card from Overview, you can start typing as soon as the cursor appears in **Type a message…**. You can type or paste `@` as part of your message. Click **Send** or press **Return** to send your follow-up. Use **Shift-Return** for a new line. If Vim navigation is enabled, **⌘Return** sends and **Return** starts a new line. When you send to a running agent, your message fades into place alongside the agent’s work. If the run has ended, sending starts a new run in the same conversation. Answer any pending question or permission request first.

When the agent has switched branches in its task folder, send your next instruction here as usual. The same agent continues in that folder with your selected permissions. Chief keeps your edits and any Git operation in progress.

If a length message appears, shorten the text or split it across messages. Your draft stays in the box until you can send it.

If a Claude run finishes successfully just as you send a follow-up, Chief can start the next run with that message. You can read the previous result and see your message once in the same conversation. If the run fails or is stopped and Chief tells you the message was not accepted, review your draft and send it again when you want to continue.

Click **+** to attach files or point the agent to a folder on your Mac. Command-click to select several items together. Their names or image previews appear above your draft. Supported attachments vary by agent. If the agent rejects an attachment, remove it and try a supported type or describe it in text. You can return to finish an unsent draft after opening a different conversation.

When a follow-up appears in the conversation, click **Show full text** to see its attachments. Available images appear as thumbnails. Click a thumbnail to view the original in Quick Look, where you can open it in an app. Other files and images that Chief can't read appear by filename. Click **Collapse text** to return to the compact message.

If Chief is still connected to a background service from before an update, your message appears when the agent records it.

When you send from the latest finished result, the **Execution** sidecard opens for the new run. When you resize the window, the input box follows its column and keeps your place in the draft. The input box moves beneath the sidecard and stays there as the run starts. You can keep reading the previous answer where you left off. Its work summary stays open or closed as you left it. You may see **Connecting to Codex** while the run starts. **Running** means Codex has started working on your message. You can fold the sidecard or switch to another one while you wait. When the new run finishes, its answer appears in the main reading area.

You can start writing the next message while Chief confirms the previous send. When the input box switches to the new run, your next draft goes with it. If another window has already saved a draft for the new run, its text appears before yours. If the send is rejected, Chief puts the earlier message above your new text so you can review both before sending. While you are still editing that draft, **⌘Z** removes the newer text and **⇧⌘Z** restores it.

If Chief says another window edited the draft and it stayed on the original result, the input box still belongs to that earlier run. Sending from there tries to start a separate conversation. To continue the latest run, copy any text you want to use, click **×** to return to Overview, and reopen the task’s card. You can then paste your text and send it. The saved draft stays with the earlier result.

## Revisit or branch from an earlier run

When there are several runs to read, look for the short horizontal lines halfway down the left edge of the reading area. Each line in **Conversation contents** represents a run, from oldest at the top to newest at the bottom. The darker line marks the run on screen. Hover over a line and it extends to the right, along with the lines nearest to it.

Pause over a line to preview the run. Once the preview opens, move straight to another line to see its run immediately. Click a line to read that run. With keyboard focus on **Conversation contents**, use the Up and Down arrows to preview runs and Return to open one. Click the newest run’s line to return to it. You can then press Up to preview the previous run again. Any newer work keeps going while you read.

With a trackpad, you can also move one run at a time. Scroll to the top for the previous run or the bottom for the next. Lift your fingers, then make a brisk two-finger pull past the same edge to preview the run’s title. For a gentler pull, let the page rest at the edge for a quarter of a second before you start. The same vertical gesture works with the pointer over a table. The rounded glass strip slides over the page and its progress ring fills as you pull. When the ring becomes a checkmark and **Release to open** appears, lift your fingers to read that run from its heading. The pages slide past each other in the main reading area while the Execution panel stays beside it when open. To stay here, release early or drag back until the prompt disappears. If the whole run fits on screen, you can pull in either available direction from the reading area.

If you send a message from an earlier run, Chief tries to start a separate conversation from that point. The original stays intact. Branching depends on whether the agent can recover the selected run's history. In a new Pi branch, Pi works in the branch’s task folder and keeps the conversation through the run you chose. If an existing Pi branch still uses an old folder, branch again from a finished run whose history is available.

## Recover an interrupted send

If you see **Check the conversation for this interrupted send**, use **Check previous receipt** when available. If Chief asks you to check the conversation yourself, look for the earlier message. Choose **Keep next draft** if it arrived or **Restore to draft** to put it back above the new text. Review the draft before sending again.

If Chief says a branch was created but the message didn't send, choose what to keep and continue in that branch. If you see **Finish previous receipt cleanup**, click it before trying to send again.

[Back to the product guide](README.md)

With keyboard navigation enabled, **K** opens the previous run and **J** opens the next. [Keyboard navigation](keyboard-navigation.md#move-around-and-write)
