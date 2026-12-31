# Agents

This sets up an `agent` user to run Claude and Copilot, so that they do not run
as you. The user has no password and cannot log in, but it does have a home
directory. It has a group of its own, and you give it access to your files with
ACLs, so your files keep their group.

## Installing

To create the user, and install the scripts and tools, use the following
commands. The second one must be run as yourself:

```sh
sudo make install
make lockdown
```

The lockdown matters. Without it, the agent can read anything in your home
directory that everyone can read. Afterwards, `~/Projects` is the only thing in
your home directory that the agent can access. Use `./lockdown.sh --dry-run` to
see the changes first. The file system must support ACLs, which the lockdown
checks first. It cannot change anything that belongs to someone else, such as a
directory that Docker created as root, so it warns about those instead.

The lockdown also sets default ACLs, which take the place of your umask, so new
files in your home directory are private. Files that you move keep their old
permissions, so run it again if you move something into your home directory.

New files in `~/Projects` are the exception: the agent can read them, whatever
your umask is. Keep secrets such as tokens somewhere else. The lockdown closes
files at the top of `~/Projects` with `TOKEN` or `PYPIRC` in their names, but
only the ones that are there when it runs.

The versions of Claude and Copilot are pinned in `install_tools.sh`. To upgrade,
change the version and checksum, and then install again.

## Running

To run something as the agent user, use the following commands:

```sh
as-agent claude
as-agent copilot
as-agent bash
```

The agent user has its own settings, so you need to log in the first time. You
can read most of its home directory, but use `as-agent` to change anything in
it. To always use the agent user, add an alias to your `~/.bashrc`:

```sh
alias claude="as-agent claude"
```

Claude and Copilot do not ask for permission before they run commands or edit
files, because the agent user limits what they can reach. They can still read
your projects, edit the shared ones, use the network, and use any account the
agent is logged in to. See [Limits](#limits) for more. To have them ask first,
use the following commands:

```sh
as-agent env claude
as-agent env copilot
```

They also ask first if you start them from `as-agent bash`.

## Sharing Projects

The agent can read your projects, but usually it cannot edit them. To allow it
to edit a project, use the following command:

```sh
agent-share ~/Projects/my_project
```

This gives the agent write access with ACLs. It sets default ACLs as well, so
you can both edit any new files. Files that others cannot read are left alone,
so the agent cannot read or edit them. It can still delete or replace them,
for example with `git clean -fdx`, because it can write to their directory.

Some tools make private directories, such as caches, and those start out closed
to you even in a shared project. To open them, run `agent-share` again. It skips
directories that belong to someone else and are closed to you, such as a
database directory that a container created.

Git directories are read-only for the agent, because Git hooks and config run as
you. If you create or clone a repository inside a shared project, run
`agent-share` again to protect it.

Be sure to review changes before you run anything from a project that the agent
can edit, such as a Makefile or a script. That includes committing, if the
project uses hooks from a tool such as pre-commit. It also includes starting
your own Claude or Copilot there, because they load the project's settings and
instructions, and `.claude/settings.json` can have hooks that run commands.

Ignored files, such as `.venv` and `node_modules`, do not show up in `git diff`,
but the agent can still change them, and your tests and builds run them.

To stop sharing a project, take ownership of the agent's files, and then remove
its access:

```sh
agent-claim ~/Projects/my_project
agent-share --revoke ~/Projects/my_project
```

Do not share this repository. You run its Makefiles as root, so an agent that
can edit them can become root. Do not share `~/Projects/agent_config` either,
because your own Claude and Copilot load it. `agent-share` refuses to share
both, or any directory that contains them. In general, do not share anything
that you install as root.

## Agent Commits

To allow the agent to commit, give it its own clone:

```sh
cd ~/Projects/my_project
agent-clone .
as-agent --clone claude
```

The clone only has what you committed, and it is in `/home/agent/Projects`. This
also adds a remote named `agent` to your repository, so you can get the agent's
commits, and send it yours:

```sh
git fetch agent
git log main..agent/main
git push agent main:upstream-main
```

These run Git as the agent on its side, so nothing in the clone runs as you. For
the same reason, Git refuses to run as you inside the clone. Do not add it to
`safe.directory`, use `as-agent --clone git` instead.

To get the agent's uncommitted changes, so that neither of you has to commit,
use the following command in your repository:

```sh
agent-sync
```

This applies the changes in the clone's working tree to yours, as a merge, and
leaves your index alone. Each sync only brings the changes since the last one,
so you can keep editing what you pulled, and only lines that you both changed
get conflict markers. To apply everything again, for example after you throw
away what you pulled, use `agent-sync --all`.

The agent runs the same command in its clone to get your uncommitted changes.
Run it in the agent's session as `! agent-sync`, or ask the agent to run it.
Either way, the agent sees a diff of only the changes that you made, so it does
not mistake its own code in your tree for yours. Each side keeps track of what
the other already has, so neither gets back the changes that it sent.

For a large repository, use `--shared` to use your Git objects instead of
copying them. The clone can break if you delete commits that it still needs,
such as with `git gc` after a rebase. To make more than one clone, give each a
name and a remote:

```sh
agent-clone --shared --remote a0 . my_project_a0
as-agent --remote a0 claude
```

To remove a clone, fetch anything you want to keep first. Use `agent-status` to
check that nothing is left:

```sh
git remote remove agent
as-agent rm -rf /home/agent/Projects/my_project
```

The agent cannot commit in your repository, even in a shared project, because
that would let it change the Git config and hooks, which run as you. To have the
agent help with a rebase, push the branch to its clone, and fetch the result
when it is done:

```sh
git push agent my-branch
as-agent --clone claude
git fetch agent
git range-diff my-branch...agent/my-branch
```

Commits are from Claude or Copilot, depending on which one you started, or from
Agent for anything else.

The agent cannot use your GPG key, so it cannot sign commits as you. After you
review its commits, you can sign them yourself. This keeps the author, and makes
you the committer:

```sh
git rebase --force-rebase -S origin/main
```

## Claiming Files

The agent owns any files that it creates. To take ownership of them, use the
following command:

```sh
agent-claim ~/Projects/my_project
```

This asks for your sudo password. The files get your group too, so the agent
cannot keep access through its group. It skips Git directories that the agent
created, because Git trusts the hooks and config in a repository that you own.
Check those first, and then use the `--git` option, which also removes the
agent's write access to them.

## Checking Status

To see which projects the agent can write to, its clones, and anything that it
is still running, use the following command:

```sh
agent-status
```

This checks what the agent can really write to in `~/Projects`, no matter how it
got access. That includes files that it owns but made read-only, since it can
make them writable again. It also warns about Git directories that are not
protected, such as after you clone a repository inside a shared project. For
each clone, it shows commits that you have not fetched, and uncommitted changes.

## Instructions

You and the agent can share the same rules and skills for Claude and Copilot.
They are in `~/Projects/agent_config`, a clone of a private repository, because
the agent cannot access your `~/.claude` or `~/.copilot`. To link to them from
both home directories, use the following command:

```sh
make link
```

If your copy has another name, use `make link AGENT_CONFIG=PATH`. Keep it in
`~/Projects`, because the agent cannot access the rest of your home directory.
`agent-share` only refuses to share the default path, so do not share your copy.

Both tools load everything in `rules`. The whole directory is linked, so a new
rule needs no new link, but do not put rules for only one machine or user there.
After you add a skill, run `make link` again. If you remove a skill, remove the
links to it as well.

An edit to any of these files applies to both users, starting with the next
session. The agent cannot edit them, so ask your own Claude to change them.
`make link` checks that the agent cannot edit them, and `agent-share` refuses to
share them.

To try something out with only the agent, use its own `CLAUDE.md` or
`copilot-instructions.md`. These are loaded as well as the rules, and
`make link` leaves them alone. To edit them, use the following commands:

```sh
as-agent nano /home/agent/.claude/CLAUDE.md
as-agent nano /home/agent/.copilot/copilot-instructions.md
```

They add to the rules, so say so if something in them should replace a rule. The
agent can edit these files too. Delete them when you are done, or move what you
want to keep into the rules.

## Limits

The agent user limits what the agent can reach, but it is not a sandbox:

- It shares your network, so it can reach local services that do not ask for a
  password, such as a development server.
- It cannot use your display, unless the X server lets in every local user, for
  example after `xhost +local:`. Check that `xhost` lists only you.
- It cannot use cron or at, but it can leave processes running after it exits.
  To stop them all, use `as-agent pkill -u agent`.
- It can read anything outside your home directory that everyone can read, such
  as files in `/tmp` or on other disks.
- It can see the command lines of all processes, including yours, so do not put
  secrets in them.
