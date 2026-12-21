# Git cheat sheet

Quick reference for working in this repository. The workflow rules are in the
[README](../README.md#how-to-contribute).

> **Warning:** commands marked ⚠️ rewrite history or throw away work. Use them only on
> **your own branch**, never on `main`.

## Daily work
| Command | What it does |
|---|---|
| `git status` | Show what is changed, staged and untracked. Run it often. |
| `git pull --rebase` | Get the latest commits from GitHub and put your local commits on top (keeps history linear). |
| `git add <file>` | Stage a file for the next commit. |
| `git add -u` | Stage only files Git already tracks (modified/deleted); untracked files are left out. |
| `git commit -m "<title>" -m "<body>"` | Commit. Each `-m` is a paragraph: the first is the title, the next ones the body. |
| `git push` | Push your latest commits to the branch's remote. |
| `git log --oneline --graph` | Show the history compactly, with branches drawn. |

## Branches
| Command | What it does |
|---|---|
| `git checkout -b <branch>` | Create a new local branch and switch to it. |
| `git push -u origin <branch>` | Push the new branch to GitHub and link it, so later a plain `git push` works. |
| `git fetch` | Download new commits and branches from GitHub without changing your files. |
| `git rebase origin/main` | Replay your branch's commits on top of the latest `main` (run `git fetch` first). |
| `git branch -d <branch>` | Delete a local branch. Only works if it is merged; `-D` forces it. |
| `git push origin --delete <branch>` | Delete the branch on GitHub. |
| `git fetch --prune` | Remove your local references to remote branches that were deleted on GitHub. |

## Undo
| Command | What it does |
|---|---|
| `git reset <file>` / `git reset` | Unstage one file (or everything) after a wrong `git add`. Your changes stay. |
| `git reset --soft HEAD~1` | Undo the last commit, keep its changes staged. |
| ⚠️ `git reset --hard HEAD~3` | Throw away the last 3 commits **and all uncommitted changes**. Lost changes can't be recovered. |
| ⚠️ `git push --force-with-lease` | Overwrite your remote branch after a reset or rebase. Refuses if someone else pushed in the meantime. Never use plain `--force`, and never on `main`. |
| `git rm --cached <file>` | Stop tracking a file but keep it on disk (add it to `.gitignore` too). |

## Stash
| Command | What it does |
|---|---|
| `git stash` | Put uncommitted changes aside, e.g. before switching branches. |
| `git stash pop` | Bring the stashed changes back. |

## Tags
| Command | What it does |
|---|---|
| `git tag -a <name> -m "<message>"` | Create an annotated tag on the current commit. |
| `git tag` | List all tags. |
| `git tag -d <name>` | Delete a local tag. |
| `git push origin --tags` | Push tags. They are **not** pushed by a normal `git push`. |
