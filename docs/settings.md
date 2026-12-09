# Change Chief settings

## Open Settings and save changes

From **Overview**, click the **Settings** gear in the upper-right corner, press **⌘,**, or choose **Settings…** from the Chief menu. If you're reading a conversation or a Super Thread, press **⌘K** to return to Overview first.

Settings opens on **Chief Agent**, with Overview blurred behind it. Close Settings to save your agent changes. The panel folds back into Chief Bar at the bottom of the window, carrying Chief’s eyes with it. You return to the same place on the canvas. If your Mac is set to reduce motion, the panel opens and closes immediately.

If the panel stays open, check the message and complete any required choices. If a save error appears after the panel closes, reopen Settings and click **Retry saving**. If the saved settings changed elsewhere, choose **Keep my changes and retry** to apply your choices or **Discard draft and load latest settings** to use the saved ones.

## Change your workspace preferences

Open **Settings → General**. Changes take effect immediately. Chief remembers them the next time you open your workspace.

- **Interface theme** starts on **Follow System**. Choose **Light** or **Dark** to give Chief its own appearance. The Overview background and cards already on screen change with your selection; close Settings to see them without the panel. Settings, Chief Bar, its conversation and the first-run setup stay dark.
- **Vim navigation** starts off. Turn it on, close Settings and hold **⌘** in Overview to see numbers on the cards you can open. [Navigate with the keyboard](keyboard-navigation.md)
- **Full-screen wallpaper** starts off. Turn it on to use the desktop picture from the display that contains Chief. If macOS asks for access to the picture’s folder, choose **Allow**. Close Settings and enter full screen to see the picture between cards and around an open thread. Turning it off restores the plain background. [Use Overview in full screen](overview.md)

## Choose who coordinates and who can take tasks

On the **Chief Agent** tab, choose the coordinating agent in the top row and at least one agent it can assign tasks to in the bottom row. Dashed lines connect Chief to the agents it can assign work to. Use **Chief Model** to choose the coordinating agent’s model. Before switching the coordinating agent, finish work that's running, waiting for a response, or waiting to send. Close Settings, then send your next request in Chief Bar. The new agent can use recent messages you sent, Chief’s replies and the recorded outcomes of tasks Chief assigned. Right-click Chief Bar in Overview to read the saved conversation across agents.

You can change a ready agent’s settings while Chief checks the others. Close Settings, then reopen **Chief Agent** to see the saved model and reasoning choice or variant. If an agent check fails, click **Retry** to check again.

When OpenCode coordinates Chief, its **Chief Model** list omits models from the `opencode` provider whose model ID or name contains “free”, regardless of letter case. If you previously saved one, Chief shows it as **Unavailable for this role** and keeps your saved choice until you select another model. OpenCode models from other providers remain listed.

If Chief says no agents are available, install and sign in to a supported agent on your Mac, then return to the **Chief Agent** tab and click **Retry**. [Supported agents](getting-started.md#connect-an-agent)

Antigravity takes ordinary tasks. To enable it, select its multicolor A in the bottom row and look for a dashed line from Chief. Antigravity uses the account you already use in `agy`. Its installation and model checks can wait for an active Antigravity run to finish. If you need to sign in, open `agy` in Terminal. Close Settings to save, then ask Chief to assign Antigravity a task in your chosen project folder. Open the folder in Overview and click the task card to read the reply.

Chief chooses from the agents you enable and the models available when it assigns work. To give recurring tasks a particular agent and model, add a role under **Task Orchestration**.

Chief can use Artificial Analysis measurements for the specific model and reasoning effort it matched. If you ask Chief to compare models, it can compare Intelligence Index scores and cost per task when their published index versions match. A model with an unknown version stays available for assignment.

## Set up a task role

Open **Settings → Task Orchestration** to give recurring work its own agent and model. The portraits under **Task Roles** show the roles you can edit.

1. Click **Add Role** on the left below the roster. Under **Choose Harness**, select the agent that will do the work.
2. For **OpenCode**, choose **Provider** first. Then choose **Model** from that provider’s list. If you change providers, choose a model again. For other agents, start with **Model**. Review the options for your model, then click **Next**.
3. Under **When to use**, describe when Chief should use the role. For example, enter “Review a completed change for regressions before it merges.” Click **Finish**.
4. Wait for the new portrait and name to appear under **Task Roles**, then close Settings to save. The agent and model selected on **Chief Agent** generate the name and kitchen portrait. You can cancel generation in the lower panel to return to your choices. If generation fails, click **Retry** there.

To change a role, click its portrait and open **Model settings**. Edit its choices, click **Next**, then click **Save changes**. Close Settings to save. Reopen the role’s **Model settings** to check your selections. The role keeps its name and portrait. To use it for tasks, enable its agent in the bottom row on **Chief Agent**. If the saved model becomes unavailable, open the role and choose another model.

Ask Chief, “Use my code review role to check my latest change and list findings by severity.” Give the agent its instructions in your request. In Overview, a task card with the same agent and model settings shows the role’s portrait and name. [Follow a task in Overview](overview.md#check-progress-or-respond)

## Build a team from past sessions

Chief suggests roles from messages you wrote directly in Codex, Claude Code, Pi, OpenCode, or Antigravity. It starts with the last seven days. If it finds fewer than 12 dated messages, it looks back one week at a time until it has 12 or runs out of readable history. A smaller sample can still produce suggestions. Antigravity messages qualify when the replay supplies their original time.

1. In the bottom row on **Chief Agent**, enable an agent you've used recently.
2. Open **Settings → Task Orchestration**. Below the roster, click **Build Team from History** to the right of **Add Role**. The model selected on **Chief Agent** receives short excerpts of your messages and the execution settings recorded for each one, such as its agent, model, and reasoning level. You can click **Cancel** while Chief prepares suggestions.
3. In **Team Preview**, review each role's responsibilities, assigned agent and model, and the agents whose history it drew from. Chief matches each role to a model in your sample that you can still use for tasks. Clear any role you want to skip, then click **Add Selected Roles**. Any roles you already have stay in the roster.
4. Close Settings to save. You can reopen **Task Orchestration** to edit the new roles. In Chief Bar, ask Chief to use one of them by name and describe what you want it to do.

If Chief reports that some history couldn't be read, you can still review any suggestions it found. Click **Retry** after making a source available, or **Dismiss** to return to the roster. If the preview reports no matching model, enable an agent you used recently and click **Retry**. You can also dismiss the preview and choose **Add Role** to pick a model yourself.

## Set up Tag Agent and Super Thread Agent

Use **Auto-Categorization** to set up Tag Agent and **Super Thread** to set up Super Thread Agent. Auto-categorization is always on. Each page lists the agents that can run that role. Hover over a choice marked with an info icon to see what it does.

- **Use Chief** uses Chief's agent and model settings for future work.
- **Configure separately** opens with the role’s saved choices, or Chief’s choices the first time. You can edit them while the list of models updates. If a refresh fails, use **Retry** in the form. Chief keeps the separate choices when you switch modes.
- **Agent off** appears on **Super Thread** and pauses automatic report generation. Chief keeps your reports and saved choices. Pending work resumes when you turn the agent back on.

The next batch of work for each folder uses the agent you saved. Tag Agent sees the folder’s current titles and tags. Super Thread Agent can pick up recent completed work it already received for that folder, even if it has yet to write a report about it. Inbox has its own tags and report sources.

Both roles use automatic approval where their agent supports it. Pi Agent uses its native permission behavior. If Pi no longer offers the provider or model you saved, choose an available provider, model and thinking level, then close Settings to save your replacement.

Choose **OpenCode** to see its providers, models and variants. If **Loading Agent configuration…** appears, wait for the options to open, then make your selections. The separate Tag Agent and Super Thread Agent model lists omit models from the `opencode` provider whose ID or name contains “free”, regardless of letter case. **Use Chief** shows the saved Chief choice without changing it. If a saved model is marked **Unavailable for this role**, choose another listed model to replace it; Chief does not replace it automatically. If it is marked **Unavailable in catalog**, check the provider in OpenCode or choose another listed model.

When **Default configuration** is the only available variant for the model you choose, Chief selects it automatically.

[Find tags and Super Threads](reports-tags-and-changes.md)

## Reset Chief and start setup again

Open **Settings** from Overview. Press and hold the eyes at the left end of the Settings header for three seconds, until the confirmation appears. Release early or drag away to abandon the hold. Choose **Cancel** to keep working with your current settings and history.

When you choose **Erase and Restart**, Chief stops any running tasks before permanently clearing the current profile. This includes conversations, Super Threads, tags, agent settings, unsent drafts, Chief’s attachment and transfer copies, saved agent sessions, usage records, reading and command history, and local caches such as the Codex plugin catalog stored by Chief. Your project files, task folders, Git worktrees, and external agents’ accounts, credentials and history stay on disk.

After Chief restarts, the first setup page opens. If Chief reports that another window is using this profile, quit the other copy and try again. If reset stops with an error, keep the error message and reopen Chief. It finishes a pending erase before opening the workspace.

## Change the interface language

Chief uses Simplified Chinese when Chinese is first in your Mac's preferred languages. It uses English when English or any other language is first. To change the order, go to **System Settings → General → Language & Region** and check the labels in Chief after macOS applies the change.

[Back to the product guide](README.md)
