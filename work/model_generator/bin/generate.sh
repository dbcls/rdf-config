#!/bin/bash

set -e

# shellcheck disable=SC2046
# shellcheck disable=SC2086
script_dir=$(cd $(dirname $0) ; pwd)
# input_dir="$script_dir/../input/entire_void_plus_T"
# input_dir="$script_dir/../input/rdf-portal"
input_dir="$script_dir/../input/per_dataset"

cd "$script_dir/../../.."

# shellcheck disable=SC2045
# shellcheck disable=SC2086
for void_file in $(ls $input_dir/*.ttl); do
  output_dir="work/model_generator/output/rdfportal/$(basename "$void_file" .ttl)"

  echo "Processing $void_file..." >&2

  if [ ! -d "$output_dir" ]; then
    mkdir -p $output_dir
  fi

  # if ! timeout 60s bundle exec rdf-config --debug --model :void --output "$output_dir" "$void_file"; then
  #   echo -e "\033[31mTimeout: $void_file took longer than 60 seconds.\033[0m" >&2
  # fi
  bundle exec rdf-config --model :void --output "$output_dir" "$void_file"

  echo
done
