#!/bin/bash

usage() {
    cat <<EOF
Usage: $(basename "$0") [-n <namespace>] [-h]

Scan pods in a Kubernetes namespace and report Java JVM memory flags (in MB).

Options:
  -n <namespace>  Target Kubernetes namespace (defaults to current kubectl context namespace, or 'default')
  -h, --help      Show this help message and exit

Examples:
  $(basename "$0")              # Scan pods in the active kubectl context namespace
  $(basename "$0") -n mifosx    # Scan pods in the 'mifosx' namespace
  $(basename "$0") -n paymenthub
EOF
}

NAMESPACE=""

if [[ "${1:-}" == "--help" ]]; then
    usage
    exit 0
fi

while getopts ":n:h" opt; do
    case "$opt" in
        n)
            if [[ -z "$OPTARG" || "$OPTARG" == -* ]]; then
                echo "Error: -n requires a valid namespace name." >&2
                usage >&2
                exit 1
            fi
            NAMESPACE="$OPTARG"
            ;;
        h)
            usage
            exit 0
            ;;
        :)
            echo "Error: Option -$OPTARG requires an argument." >&2
            usage >&2
            exit 1
            ;;
        \?)
            echo "Error: Unknown option -$OPTARG." >&2
            usage >&2
            exit 1
            ;;
    esac
done
shift $((OPTIND - 1))

if [ $# -gt 0 ]; then
    echo "Error: unexpected argument '$1'. Did you mean: -n $1" >&2
    usage >&2
    exit 1
fi

# Check if kubectl is installed
if ! command -v kubectl &> /dev/null; then
    echo "Error: kubectl is not installed." >&2
    exit 1
fi

# Check if bc is installed
if ! command -v bc &> /dev/null; then
    echo "Error: bc is not installed. Please install it (e.g., 'sudo apt install bc')." >&2
    exit 1
fi

# Fall back to current kubectl context namespace if -n was not provided
if [ -z "$NAMESPACE" ]; then
    NAMESPACE=$(kubectl config view --minify --output 'jsonpath={..namespace}')
    NAMESPACE=${NAMESPACE:-default}
fi

# Verify target namespace exists
if ! kubectl get namespace "$NAMESPACE" &> /dev/null; then
    echo "Error: could not find namespace '$NAMESPACE'." >&2
    exit 1
fi

echo "Scanning pods in namespace: $NAMESPACE"
echo "----------------------------------------"

# Get all pods in the current namespace
PODS=$(kubectl get pods -n "$NAMESPACE" -o jsonpath='{range .items[*]}{.metadata.name}{"\n"}{end}')

# Check if any pods were found
if [ -z "$PODS" ]; then
    echo "No pods found in namespace $NAMESPACE."
    exit 0
fi

# Function to convert bytes to MB
bytes_to_mb() {
    local bytes=$1
    echo "scale=2; $bytes / 1048576" | bc
}

# Iterate over each pod
while IFS= read -r POD; do
    # Check if PID 1 is a Java process
    JAVA_CHECK=$(kubectl exec -n "$NAMESPACE" "$POD" -- sh -c 'if [ -f /proc/1/cmdline ]; then cat /proc/1/cmdline | grep -q java && echo "java"; else ps -p 1 | grep java && echo "java"; fi' 2>/dev/null)
    
    if [ "$JAVA_CHECK" = "java" ]; then
        # Run jcmd with PID 1 to get VM flags
        JCMD_OUTPUT=$(kubectl exec -n "$NAMESPACE" "$POD" -- jcmd 1 VM.flags 2>/dev/null)
        
        # Check if jcmd returned valid data
        if [ $? -eq 0 ] && [ -n "$JCMD_OUTPUT" ]; then
            # Extract memory-related flags
            MEMORY_FLAGS=$(echo "$JCMD_OUTPUT" | grep -oE '\-XX:(InitialHeapSize|MaxHeapSize|SoftMaxHeapSize|MinHeapSize|MaxNewSize|NewSize|OldSize|MinHeapDeltaBytes|NonNMethodCodeHeapSize|NonProfiledCodeHeapSize|ProfiledCodeHeapSize|ReservedCodeCacheSize)=[0-9]+' | sort)
            if [ -n "$MEMORY_FLAGS" ]; then
                echo "Pod: $POD (Java PID: 1)"
                echo "Memory Parameters (MB):"
                echo "$MEMORY_FLAGS" | while IFS= read -r line; do
                    flag=$(echo "$line" | cut -d'=' -f1 | sed 's/^-XX://')
                    value=$(echo "$line" | cut -d'=' -f2)
                    if [[ "$value" =~ ^[0-9]+$ ]]; then
                        mb=$(bytes_to_mb "$value")
                        printf "  %s:%s MB\n" "$flag" "$mb"
                    fi
                done
                echo "----------------------------------------"
            fi
        fi
    fi
done <<< "$PODS"