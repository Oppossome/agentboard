# Common commands. `make` alone lists them.
#
# Each one runs inside nix-shell, or directly if you're in one already. The database runs
# in Docker.

NIX = $(if $(IN_NIX_SHELL),sh -c,nix-shell --run)

.DEFAULT_GOAL := help
.PHONY: help setup deps db db-stop db-status psql migrate rollback run run-steady iex \
	runner test test-all format precommit image owner-link project key mockup mockup-test

help: ## Lists the commands
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | \
		awk -F ':.*## ' '!seen[$$1]++ { printf "  make %-12s %s\n", $$1, $$2 }'

## Setting up

setup: db ## Once: Elixir's tools, the dependencies and the database
	$(NIX) 'mix local.hex --force && mix local.rebar --force && mix setup'

deps: ## Gets the dependencies, after getting newer code
	$(NIX) 'mix deps.get'

## The database

db: ## Starts the database
	docker compose up --detach --wait

db-stop: ## Stops the database and keeps its data
	docker compose down

db-status: ## Says whether the database runs
	docker compose ps

psql: db ## Opens the development database
	docker compose exec postgres psql --username=postgres agentboard_dev

migrate: db ## Brings the database up to date
	$(NIX) 'mix ecto.migrate'

rollback: db ## Takes back the newest migration
	$(NIX) 'mix ecto.rollback'

## Running it

run: db ## Starts the server and the runner, at http://localhost:4000
	$(NIX) 'mix phx.server'

# Phoenix decides about reloading when it's compiled, so this has its own build.
run-steady: db ## Like run, but keeps the code it started with when files change
	$(NIX) 'export AGENTBOARD_RELOAD=off MIX_BUILD_PATH="$(CURDIR)/_build/steady"; \
		mix assets.build && mix phx.server'

iex: db ## Like run, with an Elixir shell
	$(NIX) 'iex -S mix phx.server'

runner: db ## Only the runner, for a server with AGENTBOARD_RUNNER=off
	$(NIX) 'mix agentboard.runner'

owner-link: db ## A new link for the owner, who forgot their password
	$(NIX) 'mix agentboard.owner'

project: ## Gives a space its project: make project PREFIX=AB FROM=~/code/shop
	@test -n "$(PREFIX)" -a -n "$(FROM)" || { echo "Say which: make project PREFIX=AB FROM=~/code/shop"; exit 1; }
	$(NIX) 'mix agentboard.project "$(PREFIX)" "$(FROM)"'

key: ## Asks for the OpenRouter key and saves it for the runner
	$(NIX) 'mix agentboard.key'

## Checking

test: db ## Runs the tests, except those in a browser
	$(NIX) 'mix test'

test-all: db ## Runs all tests, also those in a browser
	$(NIX) 'mix test --include browser'

format: ## Formats the code
	$(NIX) 'mix format'

precommit: db ## Checks everything before a commit, in about two minutes
	$(NIX) 'mix precommit'

image: ## Builds the image for a server and tries it out
	docker build --tag agentboard .
	rel/test-image.sh agentboard

## The mock-up

mockup: ## Writes the guide and the full-screen app from tools/mk.pl
	perl docs/mockup/tools/mk.pl

mockup-test: mockup ## Tests the mock-up in Chromium
	$(NIX) 'zsh docs/mockup/tools/run.sh'
