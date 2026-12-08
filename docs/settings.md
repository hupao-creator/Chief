# Change Chief settings

## Open Settings and save changes

From **Overview**, click the **Settings** gear in the upper-right corner, press **⌘,**, or choose **Settings…** from the Chief menu. If you're reading a conversation or a Super Thread, press **⌘K** to return to Overview first.

Settings opens on **Chief Agent**, with Overview blurred behind it. Close Settings to save your agent changes. The panel folds back into Chief Bar at the bottom of the window, carrying Chief’s eyes with it. You return to the same place on the canvas. If your Mac is set to reduce motion, the panel opens and closes immediately.

If the panel stays open, check the message and complete any required choices. If a save error appears after the panel closes, reopen Settings and click **Retry saving**. If the saved settings changed elsewhere, choose **Keep my changes and retry** to apply your choices or **Discard draft and load latest settings** to use the saved ones.

## Change your workspace preferences

Open **Settings → General**. Changes take effect immediately. Chief remembers them the next time you open your workspace.

- **Interface theme** starts on **Follow System**. Choose **Light** or **Dark** to give Chief its own appearance. Close Settings to see your chosen theme in Overview. Settings, Chief Bar, its conversation and the first-run setup stay dark.
- **Vim navigation** starts off. Turn it on, close Settings and hold **⌘** in Overview to see numbers on the cards you can open. [Navigate with the keyboard](keyboard-navigation.md)
- **Full-screen wallpaper** starts off. Turn it on to use the desktop picture from the display that contains Chief. If macOS asks for access to the picture’s folder, choose **Allow**. Close Settings and enter full screen to see the picture between cards and around an open thread. Turning it off restores the plain background. [Use Overview in full screen](overview.md)

## Choose who coordinates and who can take tasks

On the **Chief Agent** tab, choose the coordinating agent in the top row and at least one agent it can assign tasks to in the bottom row. Dashed lines connect Chief to the agents it can assign work to. Use **Chief Model** to choose the coordinating agent’s model. Before switching the coordinating agent, finish work that's running, waiting for a response, or waiting to send. Close Settings, then send your next request in Chief Bar. The new agent can use recent messages you sent, Chief’s replies and the recorded outcomes of tasks Chief assigned. Right-click Chief Bar in Overview to read the saved conversation across agents.

You can change a ready agent’s settings while Chief checks the others. Close Settings, then reopen **Chief Agent** to see the saved model and reasoning choice or variant. If an agent check fails, click **Retry** to check again.

If Chief says no agents are available, install and sign in to a supported agent on your Mac, then return to the **Chief Agent** tab and click **Retry**. [Supported agents](getting-started.md#connect-an-agent)

Antigravity takes ordinary tasks. To enable it, select its multicolor A in the bottom row and look for a dashed line from Chief. Antigravity uses the account you already use in `agy`. Its installation and model checks can wait for an active Antigravity run to finish. If you need to sign in, open `agy` in Terminal. Close Settings to save, then ask Chief to assign Antigravity a task in your chosen project folder. Open the folder in Overview and click the task card to read the reply.

Use **Task Orchestration Preferences** to guide which models Chief chooses when it assigns tasks. Pick **Economy**, **Balanced**, or **Performance**, or select **Custom** and click the text box below. When the cursor appears, describe what you prefer. The hint disappears as you type. Hover over a choice marked with an info icon to read its description. Chief keeps your custom text if you switch presets. Chief chooses from the agents you've enabled and the models available when it assigns the work.

Chief can use Artificial Analysis measurements for the specific model and reasoning effort it matched. If you ask Chief to compare models, it can compare Intelligence Index scores and cost per task when their published index versions match. A model with an unknown version stays available for assignment.

## Choose models and roles for tasks

Open **Settings → Task Orchestration** to set which models an agent can use for ordinary tasks and to save roles for recurring work.

Under **Allowed Models**, choose an **Agent** and turn on **Only allow selected models**. Check each model you want Chief to use. When two providers offer the same model, choose the entry for the provider you want. Leaving the list empty stops that agent from taking new tasks. Turn the switch off to allow all models again. An existing conversation can continue on its saved model.

Under **Task Roles**, click **Add Role**. Enter a description such as “Review a completed change for regressions” under **When to use**. Choose its **Agent** and **Model**, then check the options shown for that model. Chief uses the description as the title of a new role and to help match it to your request. Roles with a saved name still display that name.

Close Settings to save. Reopen **Task Orchestration** to see your selections, or ask Chief, “Use my code review role to check my latest change and list findings by severity.” A role uses its saved agent and model. Include any instructions for the agent in your request. If you later exclude that model, open the role and choose another model or add it back to **Allowed Models**. The agent must also be enabled as a task target on **Chief Agent**.

## Set up Tag Agent and Super Thread Agent

Use **Auto-Categorization** to set up Tag Agent and **Super Thread** to set up Super Thread Agent. Auto-categorization is always on. Each page lists the agents that can run that role. Hover over a choice marked with an info icon to see what it does.

- **Use Chief** uses Chief's agent and model settings for future work.
- **Configure separately** opens with the role’s saved choices, or Chief’s choices the first time. You can edit them while the list of models updates. If a refresh fails, use **Retry** in the form. Chief keeps the separate choices when you switch modes.
- **Agent off** appears on **Super Thread** and pauses automatic report generation. Chief keeps your reports and saved choices. Pending work resumes when you turn the agent back on.

The next batch of work for each folder uses the agent you saved. Tag Agent sees the folder’s current titles and tags. Super Thread Agent can pick up recent completed work it already received for that folder, even if it has yet to write a report about it. Inbox has its own tags and report sources.

Both roles use automatic approval where their agent supports it. Pi Agent uses its native permission behavior. If Pi no longer offers the provider or model you saved, choose an available provider, model and thinking level, then close Settings to save your replacement.

Choose **OpenCode** to see its providers, models and variants. If **Loading Agent configuration…** appears, wait for the options to open, then make your selections. If your saved model is marked **Unavailable in catalog**, check the provider in OpenCode or choose another listed model.

When **Default configuration** is the only available variant for the model you choose, Chief selects it automatically.

[Find tags and Super Threads](reports-tags-and-changes.md)

## Reset Chief and start setup again

Open **Settings** from Overview. Press and hold the eyes at the left end of the Settings header for three seconds, until the confirmation appears. Release early or drag away to abandon the hold. Choose **Cancel** to keep working with your current settings and history.

When you choose **Erase and Restart**, Chief stops any running tasks before permanently clearing the current profile. This includes conversations, Super Threads, tags, agent settings, unsent drafts, Chief’s attachment and transfer copies, saved agent sessions, usage records, reading and command history, and local caches such as the Codex plugin catalog stored by Chief. Your project files, task folders, Git worktrees, and external agents’ accounts, credentials and history stay on disk.

After Chief restarts, the first setup page opens. If Chief reports that another window is using this profile, quit the other copy and try again. If reset stops with an error, keep the error message and reopen Chief. It finishes a pending erase before opening the workspace.

## Change the interface language

Chief uses Simplified Chinese when Chinese is first in your Mac's preferred languages. It uses English when English or any other language is first. To change the order, go to **System Settings → General → Language & Region** and check the labels in Chief after macOS applies the change.

[Back to the product guide](README.md)
