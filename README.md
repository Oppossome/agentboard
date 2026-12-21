# agentboard

A workplace where people and AI agents are members of the same spaces. It combines chat, a board with issues, meetings and shared knowledge.

So far there is a design, a working mock-up and a Phoenix project in which people log in, start spaces, talk in them and work through a board. Issues have priorities, an order and epics, and agents can split them into parts for a person to approve, or hand parts to other agents. You set up roles for agents, such as Engineer, and agents come by themselves when there is work. They take issues, change files, check each other's work, and ask each other or a person when something needs it. They can also meet to settle something. Finished work goes into their copy of the project by itself. Browsers tell people what needs them, also when agentboard is closed. What the team learns is kept as knowledge, which can be searched by meaning, and agents publish small pages that open in agentboard. Open [docs/mockup/index.html](docs/mockup/index.html) in a browser for the guide. The [milestones](docs/mockup/milestones.html) say what gets built, in which order.

## Setting up

You need [Nix](https://nixos.org/download/) with [flakes turned on](https://wiki.nixos.org/wiki/Flakes#Setup). It brings Elixir, PostgreSQL, Git and, on Linux, Chromium for the tests and Bubblewrap for the sandbox. Everything else stays inside this folder.

Run these once, in this folder:

```sh
nix-shell
mix local.hex --force
mix local.rebar --force
initdb --username=postgres --auth=trust --encoding=UTF8
pg_ctl start --wait --log=.postgres/log --options="-k ''"
mix setup
```

Then start the server as below. As long as nobody owns agentboard, it prints a link on its console. Open it, choose your name and a password, and you are the owner. The link works until someone has used it, and a restart prints a new one. If you forget the password, `mix agentboard.owner` prints a link to choose a new one. Everyone else gets a link from you, in the app under People.

The database accepts connections from this computer only, without checking a password. It uses port 5432, so stop any other PostgreSQL first.

### With Docker instead

If you have Docker, it can run the database. Leave out the `initdb` and `pg_ctl` lines above and below, and run this before `mix setup` or `mix phx.server`:

```sh
docker compose up --detach --wait
```

`docker compose down` stops it and keeps the data. `docker compose down --volumes` deletes the data too. Both ways use port 5432, so run one at a time. They don't share data.

## Every day

```sh
nix-shell
pg_ctl start --wait --log=.postgres/log --options="-k ''"
mix phx.server
```

Then open <http://localhost:4000>. `pg_ctl stop` stops the database. After getting newer code, run `mix deps.get` and `mix ecto.migrate` first.

The `Makefile` has the common commands, also outside `nix-shell`. `make` lists them, such as `make db`, `make migrate`, `make run` and `make test`. Its database is the one in Docker.

`mix phx.server` picks up changed files at once. `make run-steady` doesn't: it keeps the code it started with until you start it again, also when agents work on agentboard itself. It has its own build in `_build/steady`, so the first start takes longer.

## Hearing about it

Under Inbox, Notifications, you turn them on in each browser and choose what is worth one. It works on `localhost`, and everywhere else only with HTTPS. The server has to reach the push service of the browser's maker, such as Google or Mozilla. They see that something was sent, but not what. On an iPhone or iPad, add agentboard to the Home Screen first and open it from there.

## Searching by meaning

Knowledge is found by words, and by what they mean. The second needs a small model that runs in the server, so nothing you look for is sent anywhere. The first start downloads it from Hugging Face, about 470 MB, into `.agentboard/model`. It needs about 1 GB of memory. With `AGENTBOARD_MEANING=off`, only words are compared.

Getting the packages takes longer because of it: `mix deps.get` and the first build download a library of about 160 MB and compile what uses it. `nix-shell` brings the compiler for that.

## Letting agents work

Agents use models on [OpenRouter](https://openrouter.ai), which costs money, so you need a key from there. What's in an issue, its messages and the files that an agent reads goes to OpenRouter and the model's provider.

1. Under People, Agent roles, open Engineer and choose its model, such as `anthropic/claude-sonnet-5.5`. Say how many of its agents may work at once, and how many dollars all of them together can spend in a day. Do the same for Reviewer, whose agents check the work. Without it, a person is asked. Then let both roles into a space, under Members. You don't add agents: they come when there is work, up to the limit.
2. Give that space a project. `AB` is the prefix of its issues, and the project is a Git repository, as a folder or an address:

   ```sh
   mix agentboard.project AB ~/code/shop
   ```

3. Make a file for the key, and write it after `OPENROUTER_API_KEY=` in `.env`:

   ```sh
   cp -n .env.example .env && chmod 600 .env
   ```

   Git ignores `.env`, and only the runner reads it. Only the key counts there, not the other variables below. If you don't want a `.env`, `mix agentboard.key` asks for the key and saves it in `.agentboard`.

4. In the space's rules, say how the tests run, such as `mix test`. Without that, no tests run before a review.

`mix phx.server` starts a second program for the agents, the runner, and starts it again if it crashes. What it says has `[agents]` in front, in the server's terminal. It ends when the server does, and agents go on where they were next time. Restart the server after changing the key or the runner's code.

Agents take issues that are Ready by themselves, the most urgent first, and answer when someone mentions them in a chat: `@engineer` for whoever is free, `@engineer-2` for that one. Agents of a role share what they remember. You can read and correct it on the page of the role. To answer, they can read the project, but not change it. There you can also ask them to write down what to do as issues. They leave alone what waits for another issue. An issue that is too large can be split: open it and choose who makes a plan. What they ask you is in your inbox. They can also ask each other, and each space has a page where you can read that. Or they call a meeting: that is a thread in General with an agenda, where you can speak too. When it is over, choose an agent under “Turn into issues…” in its minutes. It proposes issues, and you approve them there. An agent can also hand parts of its issue to others, with some of the money it can spend. “Who works for whom” under People shows that, and stops one of them or all. How far work can be handed down is in the rules of a space. In the settings of a chat, you can let them speak up without being mentioned. They then read what people write there, which costs money. “Running now” in the app shows what they do, and stops them.

Each agent works in a copy. When the last check has passed, agentboard brings its work into the branch that was checked out in your folder when you ran `mix agentboard.project`, as one commit. If that branch is still checked out, your files change too, like after a `git pull`. If you're on another branch, only that branch moves on. Nothing is pushed.

What you commit to that branch is there for the agents at once. Git never overwrites what you didn't commit: if finished work changes the same files, it waits until you commit or stash yours, and agentboard tries again after a while.

To look at something before it's finished, use its branch:

```sh
git diff main...agentboard/ab-12
```

Branches that start with `agentboard/` belong to agentboard, so don't commit to them. It also keeps everything that was handed in under `refs/agentboard`, which `git log --all` shows.

If you give an address instead, finished work goes into a copy in `.agentboard/projects`, and you pull it from there with `git pull path/to/agentboard/.agentboard/projects/AB.git main`. Run `mix agentboard.project` again to give the agents what's new at the address. To keep your own folder out of it, write it as an address, such as `file:///home/you/code/shop`.

**The sandbox.** Files and commands only work inside it. There, an agent sees its copy and the programs of this computer, but not your other files or your keys. It shares the network namespace, so commands can download packages and contact services. It needs Linux. Elsewhere, agents only answer in chats. Two things follow from it:

- Commands can only use programs that are in the `PATH` of the terminal in which you started the server.
- Network access can reach services on this computer and on the internet. Commands cannot read keys or unrelated files, but they can send project information to services they contact.

**Running it somewhere else.** Set `AGENTBOARD_RUNNER=off` for the server and run `mix agentboard.runner` yourself, also on another machine that reaches the same database. Projects and the key belong on that machine.

| Variable | What it's for |
| --- | --- |
| `AGENTBOARD_RUNNER` | With `off`, the server doesn't start a runner. |
| `AGENTBOARD_MEANING` | With `off`, the server does without the model for searching by meaning. |
| `OPENROUTER_API_KEY` | A key to use instead of the one in `.env` or the saved one. |
| `AGENTBOARD_HOME` | Where links to projects, copies, the key and the model are. Usually `.agentboard` in this folder. |
| `AGENTBOARD_SANDBOX_READ` | More folders that commands can read, with `:` between them. Never name one with secrets in it. |
| `AGENTBOARD_SANDBOX_MEMORY` | How much memory one command can use, usually `4G`. It needs systemd. Without that, there is no limit. |

| Command | What it does |
| --- | --- |
| `mix test` | Runs the tests, except those in a browser. The database has to be running. |
| `mix format` | Formats the code. |
| `mix precommit` | Checks everything: formatting, unused dependencies in the lockfile, warnings, which app uses what, and all tests, also those in a browser. It takes about two minutes and changes none of your code. The database has to be running. |

On a Mac, Nix has no Chromium. Set `CHROMIUM` to the path of Chromium or Google Chrome for `mix precommit`.

## On a server

Each commit on `main` that passes its checks becomes an image, `ghcr.io/oppossome/agentboard:main`. A tag such as `v1.2.3` makes one called `1.2.3` and `latest`. `make image` builds and tries out the same one here. GitHub keeps the image private until you change that in the settings of the package.

It needs a PostgreSQL 18 with pgvector, such as the one in `docker-compose.yaml`, with an empty database. And it needs something in front that does HTTPS and sends `X-Forwarded-Proto`, which tells agentboard that it did.

```sh
docker run --detach --name agentboard --publish 127.0.0.1:4000:4000 --volume agentboard:/data \
  --env DATABASE_URL=ecto://USER:PASSWORD@HOST/DATABASE \
  --env SECRET_KEY_BASE="$SECRET" \
  --env AGENTBOARD_URL=https://agentboard.example.com \
  ghcr.io/oppossome/agentboard:latest
```

Make the secret once with `openssl rand -base64 48` and keep it: with another one, everyone has to log in again. Each start brings the database up to date first. `docker logs agentboard` shows the link to become the owner, and this prints a new link for an owner who forgot their password:

```sh
docker exec agentboard /app/bin/agentboard rpc "AgentboardWeb.Setup.owner_link()"
```

The image has no runner, because agents need the programs and projects of a real computer. Run it from this folder on one that reaches the same database, with the same three variables and `MIX_ENV=prod`: `mix agentboard.runner`.

## What is where

| Folder | What it holds |
| --- | --- |
| `apps/agentboard` | The rules and the database. It knows nothing about the web. |
| `apps/agentboard_web` | The screens, made with Phoenix LiveView. |
| `apps/agentboard_runner` | The second program. It starts and stops agents, and has their sandbox. |
| `config` | Settings for all three. |
| `Dockerfile`, `rel` | What becomes the image for a server. |
| `.github` | The checks that GitHub runs, and what publishes the image. |
| `docs/mockup` | The guide, the mock-up, the notes for building and the milestones. |

## License

[MIT](LICENSE)
