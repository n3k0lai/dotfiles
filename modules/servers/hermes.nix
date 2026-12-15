# Transitional path. One host file still imports this location; the agent
# runtime it used to hold now comes from the private input (see
# docs/agents.md, "Migration"). Delete this file in the same change that
# drops the import from that host.
{ ... }:
{ }
