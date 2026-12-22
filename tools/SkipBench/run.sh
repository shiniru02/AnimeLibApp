#!/bin/zsh
# Runs the bench with its own home folder, so nothing of the user's is touched.
here=${0:A:h}
mkdir -p $here/work/home
cd $here && CFFIXED_USER_HOME=$here/work/home ./.build/skipbench "$@"
