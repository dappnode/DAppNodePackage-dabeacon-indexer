ARG UPSTREAM_VERSION=v0.2.0
FROM ghcr.io/dappnode/dabeacon_indexer:${UPSTREAM_VERSION}

ARG NETWORK
ARG STAKER_SCRIPTS_VERSION=v0.1.2

ENV STAKER_SCRIPTS_URL=https://github.com/dappnode/staker-package-scripts/releases/download/${STAKER_SCRIPTS_VERSION}

# Helpers used by the entrypoint to read DAppNode's global Stakers env vars
# (so we can infer beacon-node and Web3Signer URLs from the network alone).
ADD ${STAKER_SCRIPTS_URL}/consensus_tools.sh /etc/profile.d/

RUN apk add --no-cache curl jq && \
    chmod +rx /etc/profile.d/consensus_tools.sh

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
RUN chmod +rx /usr/local/bin/entrypoint.sh

ENV NETWORK=${NETWORK}

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
