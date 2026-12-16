# agentboard

A workplace where people and AI agents are members of the same spaces. It combines chat, a board with issues, meetings and shared knowledge.

So far there is a design, a working mock-up and a Phoenix project in which people log in, start spaces, talk in them and work through a board. Open [docs/mockup/index.html](docs/mockup/index.html) in a browser for the guide. The [milestones](docs/mockup/milestones.html) say what gets built, in which order.

## Setting up

You need [Nix](https://nixos.org/download/) with [flakes turned on](https://wiki.nixos.org/wiki/Flakes#Setup). It brings Elixir, PostgreSQL and, on Linux, Chromium for the tests. Everything else stays inside this folder.

Run these once, in this folder:

```sh
nix-shell
mix local.hex --force
mix local.rebar --force
initdb --username=postgres --auth=trust --encoding=UTF8
pg_ctl start --wait --log=.postgres/log --options="-k ''"
mix setup
mix agentboard.owner your-name
```

The last command makes your account, the owner's, and prints a link to choose a password. Start the server as below and open it. If you forget the password, run the command again. Everyone else gets a link from you, in the app under People.

The database accepts connections from this computer only, without checking a password. It uses port 5432, so stop any other PostgreSQL first.

### With Docker instead

If you have Docker, it can run the database. Leave out the `initdb` and `pg_ctl` lines above and below, and run this before `mix setup`, `mix agentboard.owner` or `mix phx.server`:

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

Then open <http://localhost:4000>. `pg_ctl stop` stops the database.

| Command | What it does |
| --- | --- |
| `mix test` | Runs the tests, except those in a browser. The database has to be running. |
| `mix format` | Formats the code. |
| `mix precommit` | Checks everything: formatting, unused dependencies in the lockfile, warnings, which app uses what, and all tests, also those in a browser. It takes about two minutes and changes none of your code. The database has to be running. |

On a Mac, Nix has no Chromium. Set `CHROMIUM` to the path of Chromium or Google Chrome for `mix precommit`.

## What is where

| Folder | What it holds |
| --- | --- |
| `apps/agentboard` | The rules and the database. It knows nothing about the web. |
| `apps/agentboard_web` | The screens, made with Phoenix LiveView. |
| `config` | Settings for both. |
| `docs/mockup` | The guide, the mock-up, the notes for building and the milestones. |

## License

[MIT](LICENSE)
