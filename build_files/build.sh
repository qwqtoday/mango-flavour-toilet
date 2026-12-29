#!/bin/bash

set -ouex pipefail

# Copy the repository's system files into the image.
cp -avf "/ctx/system_files"/. /
