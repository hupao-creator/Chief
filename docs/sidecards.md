# Use sidecards alongside a conversation

## Watch a run in progress

When you open a task conversation with earlier runs, an active run or one waiting for you opens in the **Execution** sidecard. The previous answer stays in the main panel as its edge moves to make room. Click **Execution** to hide the sidecard and expand the main panel. Click it again to bring the sidecard back. A first run appears in the main reading area. When a run ends, read its result there.

A follow-up to a running agent appears immediately where you’re watching the run. When you send from the latest finished result, **Execution** opens. If the conversation is still loading, you’ll see the skillet tossing the agent icons above **Opening conversation…**. The run appears in its place when it is ready.

Drag the divider to adjust the panels in a side-by-side layout. In a narrow window, the panels stack. Closing a sidecard or switching to another leaves the task running.

You can open linked files directly from an answer in **Execution**. [Open a linked file](task-conversations.md#open-a-linked-file)

## Open a web page or local HTML file

Click a web or local HTML link in an agent conversation to open it beside the conversation. Use **Web page** to reopen the sidecard. In **Address**, you can enter a web address or the full path of a local HTML file. Use the toolbar to go back, go forward, or reload. If a site shows an error page, you can still read it. If loading fails and you see **Retry**, click it to try loading again.

Super Threads also open web links in a sidecard. To talk to an agent from a Super Thread, switch back to **Related executions** and open a source conversation. [Super Threads](reports-tags-and-changes.md#see-the-work-behind-a-super-thread)

## Mark up a web page and send feedback

1. In an agent conversation, open a web address and click **Annotate page**. When the panels are side by side, the message box stays open as it slides beneath the page. Click an element or drag to select an area. Press **Esc** to cancel and return to your conversation draft.
2. When **Describe the changes…** appears, write your feedback and click **Send**. You can also press **Return**, or **⌘Return** if Vim navigation is enabled. Chief sends a screenshot of the selection with your comment to that agent conversation. If the agent is waiting on a question or permission request, answer it before sending.
3. If sending fails, or the run receiving your annotations fails or stops, open **Web page** in the same conversation. This also works if you returned to Overview and another run has since started. Click the annotation count to see your original screenshots and edit the comments. You can remove annotations and edit **Additional notes…**. Click **Send annotations** to retry, or **Send text only** to send the comments without screenshots.

Recovered annotations appear alongside any newer draft. If more than 20 accumulate, each send takes the first 20 shown in the list. A completed run clears its own submitted batch. Pending annotations stay with this conversation until you quit Chief.

The regular message box follows the run you're reading, so sending from an earlier run can start a branch. Annotations go to the conversation's current work. Closing the page or canceling annotation mode brings back the regular message box. [Branch from an earlier run](task-conversations.md#revisit-or-branch-from-an-earlier-run)

[Back to the product guide](README.md)
