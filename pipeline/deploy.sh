#!/usr/bin/env bash
# Puts another version of one service into operation. For a pipeline that may do this and nothing else: it can only choose
# the version. How to set it up: docs/production/linux.md, "Update from a pipeline"
#
# Copy this file next to service.conf, look at the two lines below, and let it belong to root with mode 755.
# Usage:  sudo /opt/my-app/deploy.sh 1.4.0
set -euo pipefail

# Empty: the version of the image, or the folder below releases/ that the program runs from. A text, such as
# ghcr.io/me/my-app: or releases/, stands in front of the version, and counts in every line of service.conf and compose.yaml.
# A Compose file with several images needs it.
BEFORE=
TOOLKIT=/opt/production-toolkit

folder=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)
# update.sh refuses everything that is not a version.
exec "$TOOLKIT/linux/update.sh" --config "$folder/service.conf" --version "${1:-}" ${BEFORE:+--before "$BEFORE"}
