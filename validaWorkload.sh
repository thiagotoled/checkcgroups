#!/bin/bash

OUTPUT_FILE="pods_workloads.txt"
> "$OUTPUT_FILE"

echo "namespace,pod,workload_type,version" >> "$OUTPUT_FILE"

# Lista todos os pods, excluindo namespaces indesejados
pods=$(kubectl get pods --all-namespaces --no-headers \
  | awk '!($1 ~ /^openshift/ \
    || $1 ~ /^open-cluster/ \
    || $1 == "rhacs-operator" \
    || $1 == "stackrox" \
    || $1 == "turbo" \
    || $1 == "dynatrace" \
    || $1 == "etcd-backup-job" \
    || $1 == "istio-system" \
    || $1 == "ldap-sync-job" \
    || $1 == "metrics-debug" \
    || $1 ~ /^azure/ \
    || $1 == "argo-rollouts" \
    || $1 == "argocd-spoke" \
    || $1 == "opentelemetry-operator-system") {print $1,$2}'
)

# Agrupa por prefixo (antes do último "-") e pega só a primeira réplica
unique_pods=$(echo "$pods" | awk '{
    split($2, parts, "-");
    prefix="";
    for (i=1; i < length(parts)-1; i++) prefix = prefix parts[i] "-";
    prefix = substr(prefix, 1, length(prefix)-1);
    if (!seen[$1 "-" prefix]++) print $1,$2,prefix;
}')

print_header() {
  echo "============================================================"
  echo "Verificando workload no pod: $2 (namespace: $1)"
  echo "============================================================"
}

while read -r namespace pod container; do
    [ -z "$namespace" ] && continue
    print_header "$namespace" "$pod"

    # --- JAVA ---
    java_output=$(kubectl exec -n "$namespace" "$pod" -c "$container" -- /usr/bin/java -version 2>&1)
    java_version=$(echo "$java_output" | grep -i 'version' | head -n 1 | awk -F\" '{print $2}')

    if [ -z "$java_version" ]; then
        # Tenta IBM Java via readme.txt
        ps_output=$(kubectl exec -n "$namespace" "$pod" -c "$container" -- ps -ef 2>&1)
        if echo "$ps_output" | grep -q "/opt/ibm/java/jre/bin/java"; then
            readme_output=$(kubectl exec -n "$namespace" "$pod" -c "$container" -- cat /opt/ibm/java/docs/pt_BR/readme.txt 2>/dev/null)
            if [ $? -eq 0 ]; then
                java_version=$(echo "$readme_output" | grep -i 'Versão' | head -n 1 | awk '{print $NF}')
                vrmf_version=$(echo "$readme_output" | grep -i 'VRMF' | awk '{print $NF}')
                [ -n "$vrmf_version" ] && java_version="$java_version ($vrmf_version)"
            else
                java_version="IBM JRE (versão não disponível)"
            fi
        fi
    fi

    if [ -n "$java_version" ]; then
        echo "✅ Java encontrado: $java_version"
        echo "$namespace,$pod,Java,$java_version" >> "$OUTPUT_FILE"
        echo
        continue
    else
        echo "ℹ️ Java não encontrado."
    fi

    # --- NODE ---
    node_output=$(kubectl exec -n "$namespace" "$pod" -c "$container" -- node -v 2>&1)
    if [ $? -eq 0 ] && echo "$node_output" | grep -E -q '^v[0-9]'; then
        node_version=$(echo "$node_output" | tr -d '\r')
        echo "✅ Node encontrado: $node_version"
        echo "$namespace,$pod,Node,$node_version" >> "$OUTPUT_FILE"
        echo
        continue
    else
        # Fallback: tenta caminho específico do NodeJS 8
        node_output=$(kubectl exec -n "$namespace" "$pod" -c "$container" -- /opt/rh/rh-nodejs8/root/usr/bin/node -v 2>&1)
        if [ $? -eq 0 ] && echo "$node_output" | grep -E -q '^v[0-9]'; then
            node_version=$(echo "$node_output" | tr -d '\r')
            echo "✅ Node encontrado (via caminho alternativo): $node_version"
            echo "$namespace,$pod,Node,$node_version" >> "$OUTPUT_FILE"
            echo
            continue
        else
            # Fallback final: detecta pelo ps -ef
            ps_output=$(kubectl exec -n "$namespace" "$pod" -c "$container" -- ps -ef 2>&1)
            if echo "$ps_output" | grep -E -q '\b(node|npm)\b'; then
                echo "✅ Node detectado pelo processo (ps -ef). Versão não disponível."
                echo "$namespace,$pod,Node,N/A" >> "$OUTPUT_FILE"
                echo
                continue
            else
                echo "ℹ️ Node não encontrado."
            fi
        fi
    fi

    # --- NGINX ---
    nginx_version=""
    nginx_bin=$(kubectl exec -n "$namespace" "$pod" -c "$container" -- sh -c 'command -v nginx' 2>/dev/null)

    if [ -n "$nginx_bin" ]; then
        nginx_output=$(kubectl exec -n "$namespace" "$pod" -c "$container" -- "$nginx_bin" -v 2>&1)
        nginx_version=$(echo "$nginx_output" | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?')
    fi

    # Fallbacks para caminhos específicos
    if [ -z "$nginx_version" ]; then
        for alt_path in /opt/rh/rh-nginx18/root/usr/sbin/nginx /opt/rh/rh-nginx116/root/usr/sbin/nginx; do
            nginx_output=$(kubectl exec -n "$namespace" "$pod" -c "$container" -- "$alt_path" -v 2>&1)
            if [ $? -eq 0 ]; then
                nginx_version=$(echo "$nginx_output" | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?')
                break
            fi
        done
    fi

    if [ -n "$nginx_version" ]; then
        echo "✅ Nginx encontrado: $nginx_version"
        echo "$namespace,$pod,Nginx,$nginx_version" >> "$OUTPUT_FILE"
        echo
        continue
    else
        echo "❌ Nginx não encontrado."
    fi

    # --- DESCONHECIDO ---
    echo "⚠️ Workload não identificado"
    echo "$namespace,$pod,Desconhecido,N/A" >> "$OUTPUT_FILE"
    echo
done <<< "$unique_pods"

echo "Relatório salvo em: $OUTPUT_FILE"
