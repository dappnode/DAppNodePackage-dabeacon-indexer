#!/bin/sh
# Entrypoint for the dabeacon-indexer DAppNode package.
#
# - Infers BEACON_URL from the consensus client the user picked in the
#   DAppNode Stakers UI for $NETWORK (read via the global env
#   _DAPPNODE_GLOBAL_CONSENSUS_CLIENT_<NETWORK>).
# - Infers WEB3SIGNER_URL from the network's conventional DNS name.
# - Builds VALIDATOR_INDICES from Web3Signer-managed pubkeys + STATIC_VALIDATORS.
# - Then execs the upstream binary.

set -eu

LOG_PREFIX="[dabeacon-entrypoint]"
log() { echo "${LOG_PREFIX} $*" >&2; }

# Pulls in /etc/profile.d/consensus_tools.sh from staker-package-scripts.
# Provides get_value_from_global_env, get_web3signer_domain, get_client_network_alias.
# shellcheck disable=SC1091
. /etc/profile.d/consensus_tools.sh

SUPPORTED_NETWORKS="mainnet hoodi sepolia gnosis"

if [ -z "${NETWORK:-}" ]; then
    log "ERROR: NETWORK is unset. This is a packaging bug."
    exit 1
fi

# ── Beacon URL ──────────────────────────────────────────────────────────────
# DAppNode's Stakers UI lets the user pick a consensus client per network. The
# selection is exposed as _DAPPNODE_GLOBAL_CONSENSUS_CLIENT_<NETWORK>, holding
# the chosen package's DNP name (e.g. "lighthouse.dnp.dappnode.eth").

consensus_dnp=$(get_value_from_global_env "CONSENSUS_CLIENT" "$NETWORK" || true)
if [ -z "$consensus_dnp" ]; then
    log "ERROR: no consensus client selected for ${NETWORK} in the DAppNode Stakers UI."
    log "       Open Stakers, pick a client, and restart this package."
    exit 1
fi

consensus_alias=$(get_client_network_alias "$consensus_dnp")
client_short=$(echo "$consensus_alias" | sed 's/\.dappnode$//' | sed "s/-${NETWORK}\$//")

# Nimbus colocates the beacon API with the validator on a different port.
case "$client_short" in
    nimbus)
        beacon_service="beacon-validator"
        beacon_port="4500"
        ;;
    *)
        beacon_service="beacon-chain"
        beacon_port="3500"
        ;;
esac

BEACON_URL="http://${beacon_service}.${consensus_alias}:${beacon_port}"
export BEACON_URL
log "Inferred beacon URL: ${BEACON_URL} (consensus client: ${consensus_dnp})"
[ -n "${BACKFILL_BEACON_URL:-}" ] && log "Backfill beacon URL: ${BACKFILL_BEACON_URL}"

# ── Web3Signer URL ──────────────────────────────────────────────────────────
# The Web3Signer DAppNode package URL is deterministic per network.

if [ "${ENABLE_WEB3SIGNER_IMPORT:-true}" = "true" ]; then
    web3signer_domain=$(get_web3signer_domain "$NETWORK" "$SUPPORTED_NETWORKS")
    WEB3SIGNER_URL="http://web3signer.${web3signer_domain}:9000"
    log "Inferred Web3Signer URL: ${WEB3SIGNER_URL}"
fi

# ── Validator discovery ─────────────────────────────────────────────────────

validators=""

if [ -n "${STATIC_VALIDATORS:-}" ]; then
    validators="${STATIC_VALIDATORS}"
    log "Static validators from config: ${validators}"
fi

if [ "${ENABLE_WEB3SIGNER_IMPORT:-true}" = "true" ]; then
    log "Importing validator pubkeys from Web3Signer at ${WEB3SIGNER_URL}"
    pubkeys_json=$(curl -fsS --max-time 10 "${WEB3SIGNER_URL}/api/v1/eth2/publicKeys" 2>/dev/null || true)

    if [ -z "${pubkeys_json}" ]; then
        log "WARN: Web3Signer is unreachable or returned an empty response; continuing with the static list only."
    else
        count=$(echo "${pubkeys_json}" | jq -r 'length // 0')
        log "Web3Signer manages ${count} pubkey(s)"

        if [ "${count}" -gt 0 ]; then
            log "Resolving pubkeys → validator indices via beacon node"
            keys=$(echo "${pubkeys_json}" | jq -r '.[]')
            resolved=0
            skipped=0
            for pk in ${keys}; do
                idx=$(curl -fsS --max-time 10 \
                    "${BEACON_URL}/eth/v1/beacon/states/head/validators/${pk}" 2>/dev/null \
                    | jq -r '.data.index // empty' 2>/dev/null || true)
                if [ -n "${idx}" ]; then
                    validators="${validators:+${validators},}${idx}"
                    resolved=$((resolved + 1))
                else
                    log "  skipping pubkey ${pk} (not yet activated or beacon node could not resolve)"
                    skipped=$((skipped + 1))
                fi
            done
            log "Resolved ${resolved} pubkey(s) to validator indices; ${skipped} skipped"
        fi
    fi
fi

if [ -z "${validators}" ]; then
    log "ERROR: no validators to track."
    log "       Add validator indices via STATIC_VALIDATORS in the wizard, or"
    log "       enable Web3Signer import with at least one managed pubkey."
    exit 1
fi

# Sort + dedup so the indexer doesn't see the same index twice.
validators=$(echo "${validators}" | tr ',' '\n' | grep -E '^[0-9]+$' | sort -nu | paste -sd, -)
count=$(echo "${validators}" | tr ',' '\n' | wc -l | tr -d ' ')
log "Tracking ${count} validator(s)"

export VALIDATOR_INDICES="${validators}"

# /sbin/tini comes from the upstream image; preserve it so PID 1 reaps zombies.
exec /sbin/tini -- /app/dabeacon_indexer
