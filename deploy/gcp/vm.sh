#!/usr/bin/env bash
# Set the VM up, or change its host name:
#   deploy/gcp/vm.sh [HOST]     default: <address>.sslip.io, for trying it out
set -euo pipefail
cd "$(dirname "$0")"; . ./env.sh
IP="$(gcloud compute addresses describe sosh --region "$REGION" --format='value(address)')"
HOST="${1:-${IP//./-}.sslip.io}"
gcloud compute scp --tunnel-through-iap --zone "$ZONE" vm-setup.sh ../sosh-deploy "$VM:"
gcloud compute ssh "$VM" --tunnel-through-iap --zone "$ZONE" --command \
  "sudo HOST=$HOST IMAGES=$IMAGE BUCKET=$BUCKET bash ./vm-setup.sh"
echo "==> https://$HOST"
