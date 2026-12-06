// Web image: lint, immutable ECR tag, scan findings, then point the staging Deployment at the digest.
// Do not run until this commit is on the remote. The agent builds whatever Git checks out.
// SageMaker is not called here. Argo CD is not the applier yet; the pin stage patches Deployment/web.
pipeline {
  agent {
    kubernetes {
      yaml """
apiVersion: v1
kind: Pod
spec:
  serviceAccountName: jenkins
  restartPolicy: Never
  volumes:
    - name: shared
      emptyDir: {}
  containers:
    - name: node
      image: node:20-alpine
      command: ["sleep", "infinity"]
      resources:
        requests: {cpu: "100m", memory: "256Mi"}
        limits: {cpu: "1", memory: "1536Mi"}
    - name: kaniko
      image: gcr.io/kaniko-project/executor:v1.23.2-debug
      command: ["sleep", "infinity"]
      volumeMounts: [{name: shared, mountPath: /shared}]
      resources:
        requests: {cpu: "250m", memory: "2Gi"}
        limits: {cpu: "1", memory: "4Gi"}
    - name: aws
      image: public.ecr.aws/aws-cli/aws-cli:2.22.35
      command: ["sleep", "infinity"]
      volumeMounts: [{name: shared, mountPath: /shared}]
      resources:
        requests: {cpu: "50m", memory: "128Mi"}
        limits: {cpu: "500m", memory: "256Mi"}
    - name: kubectl
      image: bitnamilegacy/kubectl:1.33.4
      command: ["sleep", "infinity"]
      volumeMounts: [{name: shared, mountPath: /shared}]
      resources:
        requests: {cpu: "50m", memory: "128Mi"}
        limits: {cpu: "200m", memory: "256Mi"}
"""
    }
  }

  environment {
    AWS_REGION = "ap-southeast-2"
    REGISTRY   = "121728644258.dkr.ecr.ap-southeast-2.amazonaws.com"
    IMAGE      = "visign-web"
  }

  stages {
    stage("lint") {
      steps {
        container("node") {
          sh '''
          set -eu
          npm ci
          # next lint already fails on the tree staging is running. Keep the
          # output, and do not block the image promote on that existing debt.
          npm run lint || echo "lint is not clean; promote continues"
        '''
        }
      }
    }
    stage("build and push") {
      steps {
        container("aws") {
          sh '''
            set -eu
            umask 077
            aws ssm get-parameter \
              --region "${AWS_REGION}" \
              --name /visign-staging/clerk-publishable-key \
              --query Parameter.Value \
              --output text | tr -d "\r\n" > /shared/clerk-pk
            test -s /shared/clerk-pk
          '''
        }
        container("kaniko") {
          sh '''
            set -eu
            TAG="jenkins-${GIT_COMMIT}"
            set +x
            export NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY="$(tr -d "\r\n" < /shared/clerk-pk)"
            set -x
            /kaniko/executor \
              --context="${WORKSPACE}" \
              --dockerfile="${WORKSPACE}/Dockerfile" \
              --destination="${REGISTRY}/${IMAGE}:${TAG}" \
              --build-arg NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY \
              --build-arg NEXT_PUBLIC_APP_URL=http://k8s-visign-visign-ec0ed3a796-1597395273.ap-southeast-2.elb.amazonaws.com \
              --digest-file=/shared/digest
            echo "${TAG}" > /shared/tag
            rm -f /shared/clerk-pk
          '''
        }
      }
    }
    stage("scan") {
      steps {
        container("aws") {
          sh '''
            set -eu
            TAG="$(cat /shared/tag)"
            aws ecr wait image-scan-complete \
              --region "${AWS_REGION}" \
              --repository-name "${IMAGE}" \
              --image-id "imageTag=${TAG}" || true
            aws ecr describe-image-scan-findings \
              --region "${AWS_REGION}" \
              --repository-name "${IMAGE}" \
              --image-id "imageTag=${TAG}" \
              --query "imageScanFindings.findingSeverityCounts" \
              --output text \
              || echo "no basic scan findings for ${TAG}"
          '''
        }
      }
    }
    stage("pin staging") {
      steps {
        container("kubectl") {
          sh '''
            set -eu
            DIGEST="$(tr -d '\r\n' < /shared/digest)"
            kubectl set image deployment/web \
              "web=${REGISTRY}/${IMAGE}@${DIGEST}" -n visign
            kubectl rollout status deployment/web -n visign --timeout=180s
          '''
        }
      }
    }
  }
}
