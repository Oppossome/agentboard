# The server, without the runner: agents need the programs and projects of a real computer.
# See "On a server" in README.md.

FROM elixir:1.18.6-otp-28 AS build
# GCC refuses the code of what runs the model for searching by meaning.
RUN apt-get update && apt-get install --yes --no-install-recommends clang && rm -rf /var/lib/apt/lists/*
ENV MIX_ENV=prod CXX=clang++
WORKDIR /build
RUN mix local.hex --force && mix local.rebar --force

# The packages first, because they take minutes and change rarely.
COPY mix.exs mix.lock ./
COPY apps/agentboard/mix.exs apps/agentboard/
COPY apps/agentboard_runner/mix.exs apps/agentboard_runner/
COPY apps/agentboard_web/mix.exs apps/agentboard_web/
RUN mix deps.get --only prod
COPY config/config.exs config/prod.exs config/
RUN mix deps.compile

COPY apps apps
RUN mix compile && mix do --app agentboard_web esbuild.install --if-missing + assets.deploy
COPY config/runtime.exs config/
COPY rel rel
RUN mix release

# The same Debian as above, so the same libraries.
FROM debian:trixie-slim
RUN apt-get update \
  && apt-get install --yes --no-install-recommends ca-certificates libncurses6 libssl3t64 libstdc++6 \
  && rm -rf /var/lib/apt/lists/* \
  && useradd --uid 1000 --create-home agentboard \
  && install --directory --owner=agentboard /data
COPY --from=build --chown=agentboard /build/_build/prod/rel/agentboard /app
# The model for searching by meaning is downloaded into /data.
ENV LANG=C.UTF-8 AGENTBOARD_HOME=/data AGENTBOARD_RUNNER=off
USER agentboard
WORKDIR /app
VOLUME /data
EXPOSE 4000
CMD ["/app/bin/start"]
