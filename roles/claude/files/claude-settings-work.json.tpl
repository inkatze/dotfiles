{
  "permissions": {
    "allow": "{{ op://__OP_VAULT__/__OP_ITEM__/claude_permissions_allow | json }}"
  },
  "autoMode": {
    "environment": "{{ op://__OP_VAULT__/__OP_ITEM__/claude_automode_environment | json }}"
  }
}
