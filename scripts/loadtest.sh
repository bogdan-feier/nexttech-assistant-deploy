#!/usr/bin/env bash
set -euo pipefail

K6_IMAGE=grafana/k6:2.4.0
USER_ID=0193a000-0000-7000-8000-0000000010ad
ROOT=$(cd "$(dirname "$0")/.." && pwd)

db() {
  kubectl exec -i "$(kubectl get pod -l cnpg.io/cluster=assistant-db,cnpg.io/instanceRole=primary -o name)" \
    -c postgres -- psql -U postgres -d assistant -v ON_ERROR_STOP=1 -q
}

remove_user() {
  db <<SQL
delete from cv_reminders where user_id = '$USER_ID';
delete from conversations where user_id = '$USER_ID';
delete from cv_versions where user_id = '$USER_ID';
delete from refresh_tokens where user_id = '$USER_ID';
delete from user_roles where user_id = '$USER_ID';
delete from users where id = '$USER_ID';
SQL
}

curl -sf -o /dev/null --max-time 5 http://localhost:11434/ ||
  { echo "Ollama isn't answering on localhost:11434: start it, then run the load test." >&2; exit 1; }

remove_user
trap remove_user EXIT
db <<SQL
insert into users (id, email, password_hash, full_name) values ('$USER_ID', 'loadtest@example.test', '!', 'Load Test');
insert into user_roles (user_id, role) values ('$USER_ID', 'EMPLOYEE');
SQL

JWT_SECRET=$(kubectl get secret assistant-nexttech-assistant-api-secret -o jsonpath='{.data.JWT__SECRET_KEY}' | base64 -d)
export JWT_SECRET USER_ID

docker run --rm -i --network host -e JWT_SECRET -e USER_ID "$K6_IMAGE" run --quiet "$@" - <"$ROOT/loadtest/chat.js"
