# Names shared by the scripts here. Override any of them in the environment.
PROJECT="${PROJECT:-sosh-518818}"
REGION="${REGION:-us-east1}"
ZONE="${ZONE:-us-east1-b}"
VM="${VM:-sosh}"
MACHINE="${MACHINE:-e2-medium}"
BUCKET="${BUCKET:-$PROJECT-backups}"
IMAGE="$REGION-docker.pkg.dev/$PROJECT/sosh/sosh"
export CLOUDSDK_CORE_PROJECT="$PROJECT" CLOUDSDK_CORE_DISABLE_PROMPTS=1
