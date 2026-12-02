#!/usr/bin/env bash
# Docker backend rendering. Sourced by both entry scripts.

# Every `docker compose ... run` goes through here so the per-user project name
# (-p "$COMPOSE_PROJECT") and orphan reclamation are always passed (see
# docs/development.md invariants).
docker_compose_run() {
  docker compose -p "$COMPOSE_PROJECT" -f "$SANDBOX_COMPOSE_DIR/docker-compose.yml" run \
    --remove-orphans "$@"
}

# Render and run the selected agent in a one-shot Docker container.
# The emitted argv is the regression lock in tests/launcher/test.sh.
run_docker_agent() {
  docker_compose_run \
    --rm \
    -e HOME="${SANDBOX_HOME}" \
    "${PROXY_ENV_ARGS[@]}" \
    "${HOST_SETTINGS_ENV_ARGS[@]}" \
    "${HOST_SETTINGS_VOLUME_ARGS[@]}" \
    "${AUTO_ENV_ARGS[@]}" \
    "${TOOL_ENV_ARGS[@]}" \
    "${GIT_ENV_ARGS[@]}" \
    "${GIT_MODE_ENV_ARGS[@]}" \
    "${GIT_VOLUME_ARGS[@]}" \
    "${TOOL_VOLUME_ARGS[@]}" \
    "${SANDBOX_INFO_VOLUME_ARGS[@]}" \
    "${GIT_POLICY_VOLUME_ARGS[@]}" \
    "${BROWSER_ENV_ARGS[@]}" \
    "${BROWSER_VOLUME_ARGS[@]}" \
    "${EXTRA_MOUNT_VOLUME_ARGS[@]}" \
    -it ai-agent \
    npx --yes "$TOOL_PACKAGE" "${TOOL_DEFAULT_ARGS[@]}" "${TOOL_INSTRUCTION_ARGS[@]}" "${TOOL_USER_ARGS[@]}"
}
