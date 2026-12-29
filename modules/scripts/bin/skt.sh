#!/usr/bin/env bash
# skt - ssh to a server and into its tmux session: the short name of `turna ssh`.
#
# Sessions, jump hosts, tunnels and the list are part of turna now. Usage: skt -h
exec turna ssh "$@"
