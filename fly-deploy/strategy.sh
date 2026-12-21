#!/usr/bin/env bash
# Run from the caller's project directory. Unknown DB state means stop.
set -euo pipefail

case "$STRATEGY" in
    stop|rolling)
        echo "strategy=$STRATEGY" >> "$GITHUB_OUTPUT"
        exit 0
        ;;
    auto) ;;
    *) echo "::error::strategy must be stop, rolling or auto, not '$STRATEGY'"; exit 1 ;;
esac

# Review apps can scale to zero between the database probe and the rollout.
# Rolling may leave those Machines stopped and time out on their health checks.
# Use the existing review-app secret so callers can keep the default strategy.
if grep -Eq '^REVIEWAPP=true[[:space:]]*$' <<< "${SECRETS:-}"; then
    echo "Review app: using stop so Machines are started after deployment."
    echo "strategy=stop" >> "$GITHUB_OUTPUT"
    exit 0
fi

# Non-Alembic apps can use the default strategy too. Without migration
# information, use the same conservative fallback as an unavailable database.
if ! command -v alembic >/dev/null 2>&1; then
    echo "Alembic is not available; using stop."
    echo "strategy=stop" >> "$GITHUB_OUTPUT"
    exit 0
fi

heads=$(alembic -c "$ALEMBIC_CONFIG" heads | awk '{print $1}' | sort)
selected_strategy=stop
# Query the running app's database, not the previous Git commit: deployments
# can be skipped or fail after migrations have already been applied.
# DATABASE_URL must expand on the remote Machine.
# shellcheck disable=SC2016
if current=$(flyctl ssh console -a "$APP" --quiet -C 'sh -c '\''psql "$DATABASE_URL" -XAt --set ON_ERROR_STOP=on -c "SELECT version_num FROM public.alembic_version ORDER BY version_num"'\'''); then
    # Even with --quiet, flyctl announces its choice on stdout when several Machines are running.
    current=$(sed -E '1{/^No machine specified, using [^ ]+ in region [^ ]+$/d;}' <<< "$current")
    if [[ -n "$current" && "$current" == "$heads" ]]; then
        selected_strategy=rolling
    fi
else
    echo "Could not read the deployed database revision; using stop." >&2
fi

echo "Deployment strategy: $selected_strategy"
echo "strategy=$selected_strategy" >> "$GITHUB_OUTPUT"
