# Source this to point the shared scripts and the AWS CLI at the local kind environment:
#   . visign/deploy/scripts/local-env.sh
export KUBE_CONTEXT=kind-visign-local
export AWS_ENDPOINT_URL=http://localhost:8333 AWS_DEFAULT_REGION=us-east-2
export AWS_ACCESS_KEY_ID=local AWS_SECRET_ACCESS_KEY=local   # the local S3 accepts any key
export BUCKET=visign-artifacts
export IMAGE=visign-registry:5000/visign-model
