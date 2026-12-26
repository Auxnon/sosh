#!/usr/bin/env bash
# Make everything sosh needs in the Google Cloud project: network, address,
# disk, backups, image registry, VM. Safe to run again: what's there is kept.
# It costs money from the moment the VM exists.
set -euo pipefail
cd "$(dirname "$0")"; . ./env.sh
say() { printf '==> %s\n' "$*"; }
# have <describe command...> || create
have() { "$@" >/dev/null 2>&1; }

gcloud services enable compute.googleapis.com artifactregistry.googleapis.com \
  cloudbuild.googleapis.com iap.googleapis.com oslogin.googleapis.com

say "network: 80 and 443 from anywhere, ssh only through IAP"
have gcloud compute networks describe sosh || gcloud compute networks create sosh --subnet-mode=custom
have gcloud compute networks subnets describe sosh --region "$REGION" ||
  gcloud compute networks subnets create sosh --network sosh --region "$REGION" --range 10.10.0.0/24
have gcloud compute firewall-rules describe sosh-web ||
  gcloud compute firewall-rules create sosh-web --network sosh --allow tcp:80,tcp:443,udp:443 --source-ranges 0.0.0.0/0
have gcloud compute firewall-rules describe sosh-iap-ssh ||
  gcloud compute firewall-rules create sosh-iap-ssh --network sosh --allow tcp:22 --source-ranges 35.235.240.0/20
have gcloud compute addresses describe sosh --region "$REGION" ||
  gcloud compute addresses create sosh --region "$REGION"

say "image registry and backup bucket"
have gcloud artifacts repositories describe sosh --location "$REGION" ||
  gcloud artifacts repositories create sosh --location "$REGION" --repository-format docker
have gcloud storage buckets describe "gs://$BUCKET" ||
  gcloud storage buckets create "gs://$BUCKET" --location "$REGION" \
    --uniform-bucket-level-access --public-access-prevention
gcloud storage buckets update "gs://$BUCKET" --lifecycle-file=lifecycle.json

say "service accounts: the VM pulls images and adds backups; the builder pushes images"
for sa in sosh-vm sosh-build; do
  have gcloud iam service-accounts describe "$sa@$PROJECT.iam.gserviceaccount.com" ||
    gcloud iam service-accounts create "$sa"
done
VM_SA="sosh-vm@$PROJECT.iam.gserviceaccount.com"
BUILD_SA="sosh-build@$PROJECT.iam.gserviceaccount.com"
# a new account can take a little while to be seen by IAM
retry() { for _ in 1 2 3 4 5 6; do "$@" >/dev/null 2>&1 && return; sleep 5; done; "$@" >/dev/null; }
retry gcloud artifacts repositories add-iam-policy-binding sosh --location "$REGION" \
  --member "serviceAccount:$VM_SA" --role roles/artifactregistry.reader
retry gcloud artifacts repositories add-iam-policy-binding sosh --location "$REGION" \
  --member "serviceAccount:$BUILD_SA" --role roles/artifactregistry.writer
# (it can add backups, not read, change or delete them)
retry gcloud storage buckets add-iam-policy-binding "gs://$BUCKET" \
  --member "serviceAccount:$VM_SA" --role roles/storage.objectCreator
retry gcloud projects add-iam-policy-binding "$PROJECT" --condition=None \
  --member "serviceAccount:$BUILD_SA" --role roles/logging.logWriter
have gcloud storage buckets describe "gs://$PROJECT-build" ||
  gcloud storage buckets create "gs://$PROJECT-build" --location "$REGION" \
    --uniform-bucket-level-access --public-access-prevention
gcloud storage buckets update "gs://$PROJECT-build" --lifecycle-file=lifecycle.json
retry gcloud storage buckets add-iam-policy-binding "gs://$PROJECT-build" \
  --member "serviceAccount:$BUILD_SA" --role roles/storage.objectViewer

say "data disk, with a snapshot a day"
have gcloud compute disks describe sosh-data --zone "$ZONE" ||
  gcloud compute disks create sosh-data --zone "$ZONE" --size 20GB --type pd-balanced
have gcloud compute resource-policies describe sosh-daily --region "$REGION" ||
  gcloud compute resource-policies create snapshot-schedule sosh-daily --region "$REGION" \
    --start-time 08:00 --daily-schedule --max-retention-days 7
gcloud compute disks describe sosh-data --zone "$ZONE" --format='value(resourcePolicies)' | grep -q sosh-daily ||
  gcloud compute disks add-resource-policies sosh-data --zone "$ZONE" --resource-policies sosh-daily

say "the VM ($MACHINE)"
have gcloud compute instances describe "$VM" --zone "$ZONE" ||
  gcloud compute instances create "$VM" --zone "$ZONE" --machine-type "$MACHINE" \
    --image-family debian-13 --image-project debian-cloud \
    --boot-disk-size 20GB --boot-disk-type pd-balanced \
    --disk name=sosh-data,device-name=sosh-data,auto-delete=no \
    --network sosh --subnet sosh --address sosh \
    --service-account "$VM_SA" --scopes cloud-platform \
    --metadata enable-oslogin=TRUE --shielded-secure-boot --deletion-protection
say "address: $(gcloud compute addresses describe sosh --region "$REGION" --format='value(address)')"
