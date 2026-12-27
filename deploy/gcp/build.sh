#!/usr/bin/env bash
# Build the server image from a commit (default HEAD) on Cloud Build and put
# it in the project's registry. Only what's committed is sent.
#   deploy/gcp/build.sh [REF] [--async]
set -euo pipefail
cd "$(dirname "$0")"; . ./env.sh
REF=HEAD; [ $# -eq 0 ] || [ "$1" = --async ] || { REF="$1"; shift; }
ROOT="$(git rev-parse --show-toplevel)"
SHA="$(git rev-parse --short "$REF^{commit}")"
W="$(mktemp -d)"; trap 'rm -rf "$W"' EXIT
git -C "$ROOT" archive --format=tar.gz -o "$W/src.tgz" "$SHA" Containerfile .dockerignore client server android/app/src/main/res/font
gcloud builds submit "$W/src.tgz" --config cloudbuild.yaml "$@" \
  --gcs-source-staging-dir "gs://$PROJECT-build/source" \
  --service-account "projects/$PROJECT/serviceAccounts/sosh-build@$PROJECT.iam.gserviceaccount.com" \
  --substitutions "_IMAGE=$IMAGE,_SHA=$SHA"
