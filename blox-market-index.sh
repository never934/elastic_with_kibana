#!/bin/bash
# Logs of the Roblox game Blox Market (game "BloxMarket"): Vector (vector/vector.yaml) puts them into day indices
# blox-market-YYYY.MM.DD by the receive time "timestamp" (UTC); each is deleted 90 days after the day in its name.
# Their own index, not unity-events*: the game's fields are typed here once (index template) and don't mix with Unity's.
#
# Order on the logs server, from the lead's machine (the password stays in the node01 container):
#   ssh root@<server> 'bash -s check'  < blox-market-index.sh  # read-only
#   ssh root@<server> 'bash -s apply'  < blox-market-index.sh  # policy, index template, Kibana index pattern; before Vector
#   deploy vector.yaml (push → Coolify)                         # BloxMarket events go to blox-market-*
#   ssh root@<server> 'bash -s verify' < blox-market-index.sh  # read-only, after the game's first logs
# Locally: ES=127.0.0.1:<port> KIBANA=127.0.0.1:<port> ES_PASSWORD=<local password> bash blox-market-index.sh <command>
set -euo pipefail
ES=${ES:-localhost:9200}
KIBANA=${KIBANA:-localhost:5601}
P=${ES_PASSWORD:-$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' \
  "$(docker ps -q --filter name=node01- | head -1)" | sed -n 's/^ELASTIC_PASSWORD=//p')}
es() { curl -sS -m 60 -u "elastic:$P" -H 'Content-Type: application/json' -X "$1" "$ES/$2" ${3:+-d "$3"}; echo; }
kb() { curl -sS -m 60 -u "elastic:$P" -H 'Content-Type: application/json' -H 'kbn-xsrf: true' -X "$1" "$KIBANA/$2" ${3:+-d "$3"}; echo; }

case "${1:-}" in
check)
  es GET '_cat/indices/blox-market*?v&s=index&h=index,health,docs.count,store.size,creation.date.string' # none before
  es GET '_ilm/status'
  es GET '_ilm/policy/blox-market-90d'      # 404 before apply
  es GET '_index_template/blox-market'      # 404 before apply
  es GET '_index_template/*?filter_path=index_templates.name,index_templates.index_template.index_patterns' # no other matches blox-market-*
  es GET '_cluster/settings?include_defaults=true&filter_path=*.action.auto_create_index,*.cluster.max_shards_per_node'
  es GET '_cluster/health?filter_path=status,active_shards,unassigned_shards' # one index a day adds a shard
  kb GET 'api/saved_objects/index-pattern/blox-market' # 404 before apply
  ;;
apply)
  # Delete phase only; the age counts from the date in the index name (index.lifecycle.parse_origination_date).
  es PUT '_ilm/policy/blox-market-90d' '{"policy":{"phases":{"delete":{"min_age":"90d","actions":{"delete":{}}}}}}'
  # One shard, no replica (one node). The game's own fields typed up front, so every day maps the same: strings are
  # keywords, numbers doubles (a first "5" must not make the field a long and cut 5.5), no date guessing; the error
  # text is searchable as text and countable as a keyword.
  es PUT '_index_template/blox-market' '{"index_patterns":["blox-market-*"],"priority":100,
    "template":{"settings":{"number_of_shards":1,"number_of_replicas":0,
      "index.lifecycle.name":"blox-market-90d","index.lifecycle.parse_origination_date":true},
    "mappings":{"date_detection":false,
      "dynamic_templates":[
        {"strings":{"match_mapping_type":"string","mapping":{"type":"keyword","ignore_above":256}}},
        {"integers":{"match_mapping_type":"long","mapping":{"type":"double"}}},
        {"doubles":{"match_mapping_type":"double","mapping":{"type":"double"}}}],
      "properties":{
        "timestamp":{"type":"date"},"create_date":{"type":"date"},
        "game":{"type":"keyword"},"type":{"type":"keyword"},"action":{"type":"keyword"},
        "log_level":{"type":"byte"},"version":{"type":"long"},"facility":{"type":"keyword"},
        "server_id":{"type":"keyword"},"user_id":{"type":"keyword"},"user_name":{"type":"keyword"},"session_id":{"type":"keyword"},
        "platform":{"type":"keyword"},"screen":{"type":"keyword"},"locale":{"type":"keyword"},
        "error_message":{"type":"text","fields":{"keyword":{"type":"keyword","ignore_above":512}}},
        "stack_trace":{"type":"text"},"script":{"type":"keyword"}}}}}'
  # Kibana: Discover over blox-market-* by the receive time; a fixed id, so a rerun overwrites it.
  kb POST 'api/saved_objects/index-pattern/blox-market?overwrite=true' \
    '{"attributes":{"title":"blox-market-*","timeFieldName":"timestamp"}}'
  ;;
verify)
  es GET '_cat/indices/blox-market*?v&s=index&h=index,health,docs.count,creation.date.string'
  es GET 'blox-market-*/_ilm/explain?filter_path=indices.*.managed,indices.*.policy,indices.*.age,indices.*.phase,indices.*.step_info'
  es GET 'blox-market-*/_mapping/field/user_id,user_name,log_level,error_message,create_date?filter_path=*.mappings.*.mapping'
  # the last hour by type and action: the game writes, and every event is where the catalog says
  es GET 'blox-market-*/_search?size=0&filter_path=hits.total.value,aggregations.*.buckets.key,aggregations.*.buckets.doc_count' \
    '{"query":{"range":{"timestamp":{"gte":"now-1h"}}},"aggs":{"what":{"terms":{"script":"doc[\"type\"].value + \"/\" + doc[\"action\"].value","size":50}}}}'
  kb GET 'api/saved_objects/index-pattern/blox-market' | head -c 300; echo
  ;;
*)
  echo "usage: blox-market-index.sh check|apply|verify" >&2
  exit 2
  ;;
esac
