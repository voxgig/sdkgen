.PHONY: test coverage build clean publish

# npm test and npm run test-coverage build first, from an empty dist-test/, in
# their pre scripts; a build here as well would compile the SDK twice.
test:
	npm test

# Run the suite under the coverage gate (fails if SDK-source coverage drops
# below the thresholds in package.json). Use in CI to catch regressions.
coverage:
	npm run test-coverage

build:
	npm run build

clean:
	node -e "for (const p of ['dist', 'dist-test', 'node_modules']) require('fs').rmSync(p, { recursive: true, force: true })"

# --- Release: publish to npm ----------------------------------------------
# Compile, then publish this package to npm and push its release tag. Run headless
# under the boru key vault, which injects the npm auth token + the GitHub token
# (never on disk or argv):
#   boru vault exec --for=npm=<alias> --for=github=<alias> -- make publish
# boru `--dry-run` injects a filler token we detect to rehearse (build only, no
# publish/tag). set -e + tag-last: a failed publish never leaves a tag behind.
publish: SHELL := /bin/bash
VERSION = $(shell node -p "require('./package.json').version")
TAG := RELEASETAG
BORU_DRY_RUN_FILLER := BORU-DRY-RUN-FILLER-NOT-A-REAL-SECRET
publish: test
	@if git rev-parse -q --verify "refs/tags/$(TAG)" >/dev/null; then \
	  echo "tag $(TAG) already exists — bump package.json version first"; exit 1; fi
	@set -e; \
	token="$${GITHUB_TOKEN:-$$GH_TOKEN}"; \
	if [ "$$token" = "$(BORU_DRY_RUN_FILLER)" ]; then \
	  echo "[dry-run] boru filler token detected: would publish to npm and tag $(TAG); nothing pushed."; \
	  exit 0; \
	fi; \
	npm stage publish --access public --registry https://registry.npmjs.org; \
	if [ -z "$(TAG)" ]; then echo "No release tag: the model cuts none for this package."; exit 0; fi; \
	git tag -a "$(TAG)" -m "ts v$(VERSION)"; \
	url=$$(git remote get-url origin | sed -E 's#^git@github.com:#https://github.com/#'); \
	if [ -n "$$token" ] && printf '%s' "$$url" | grep -q '^https://github.com/'; then \
	  hdr="AUTHORIZATION: basic $$(printf 'x-access-token:%s' "$$token" | base64 | tr -d '\n')"; \
	  git -c http.extraheader="$$hdr" push "$$url" "$(TAG)"; \
	else \
	  git push origin "$(TAG)"; \
	fi; \
	echo "Published to npm + tag $(TAG)."
