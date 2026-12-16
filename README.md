# OntoPortal Testkit

Shared development gem for Docker-driven backend dependencies across OntoPortal components.

## Scope

This toolkit is intended to reduce copy/paste across related repos by packaging common development tooling in one place:

- Reusable `rake test:docker:*` task logic
- Shared backend profile conventions (`fs`, `ag`, `vo`, `gd`)
- Per-component overrides via `.ontoportal-testkit.yml`

## Requirements

- Docker Compose **v2.24.0 or newer**. The `runtime/no-ports*.yml` overrides use the
  `!override` merge tag, which older versions do not understand — `test:docker:*:container`
  runs will fail with a YAML parse error on those files.

## Planned Usage

In consumer components (`goo`, `ontologies_linked_data`, `ncbo_annotator`, `ncbo_recommender`, `ncbo_cron`, `ontologies_api`):

1. Add this gem as a development dependency in `Gemfile`.
2. Initialize scaffold files in the component root:

```bash
bundle exec rake test:testkit:init
```

This creates `.ontoportal-testkit.yml`, `Dockerfile`, `rakelib/ontoportal_testkit.rake` (task loader), and `.github/workflows/testkit-unit-tests.yml` if missing.
If you do not want the `rakelib` loader file, you can instead add this in component `Rakefile`:

```ruby
require "ontoportal/testkit/tasks"
```

Requiring `ontoportal/testkit/tasks` loads the component-facing `ontoportal_testkit` rake tasks from this gem (init/config/base-image/docker tasks) into the consumer component.
The docker tasks use the compose files packaged inside this gem (`docker/compose/base.yml` and `docker/compose/**/*.yml`), not compose files from the consumer repo.
Compose commands use component name from `.ontoportal-testkit.yml` (`component_name`) via `docker compose -p`, so container/network names reflect the consumer component.
For backend-scoped runs, compose scope names are suffixed per backend (and `-container` for container runs) so different backend runs can execute in parallel without collisions.

This is intentionally a practical first step. It does not yet attempt to fully centralize all CI behavior for all components.

## Dependency Services

Component-specific dependency services (for example `mgrep`) are configured independently from triplestore backend selection.

- Backend remains one of: `fs`, `ag`, `vo`, `gd`
- Dependency services are listed in `.ontoportal-testkit.yml` under `dependency_services`
- Service override files are loaded from `docker/compose/services/<service>.yml`
- `test:testkit:init` scaffolds `dependency_services: [mgrep]` by default (set `DEPENDENCY_SERVICES=` to scaffold none)

## Base Image

Use `ontoportal_testkit` as the shared Docker dependency base and keep each component Dockerfile thin.

Build the shared base image:

```bash
bundle exec rake test:testkit:docker:build_base
```

This builds both `linux/amd64` and `linux/arm64/v8` images as a local OCI archive (`tmp/*.oci.tar`).
To push a multi-arch manifest to Docker Hub, pass `push=true`:

```bash
bundle exec rake "test:testkit:docker:build_base[3.4,bookworm,ontoportal/testkit-base:ruby3.4-bookworm,true]"
```

You can override version/tag:

```bash
bundle exec rake "test:testkit:docker:build_base[3.4,bookworm,ontoportal/testkit-base:ruby3.4-bookworm]"
```

The JRE comes from Debian, which ships one Java LTS per release (bookworm: 17, trixie: 21). When building
for another distro, set `JAVA_PACKAGE` to a JRE package that exists there, e.g.
`JAVA_PACKAGE=openjdk-21-jre-headless` for trixie.

Available base images:

| Tag | Ruby | Debian | Java | Status |
|---|---|---|---|---|
| `ruby3.4-bookworm` (also `latest`) | 3.4 | bookworm | OpenJDK 17 | default |
| `ruby3.2-bullseye` | 3.2 | bullseye | OpenJDK 11 | frozen: still pullable, but no longer rebuildable since bullseye's security repository moved off `deb.debian.org` |

GitHub Actions workflow:

- File: `.github/workflows/publish-base-image.yml`
- Publishes on GitHub Release (`published`) or manual dispatch
- Supports manual dispatch with `ruby_version`, `distro`, `java_package`, `push_image`
- Docker Hub repo: `ontoportal/testkit-base`
- Release publishes immutable versioned tags like `v0.1.0-ruby3.4-bookworm`
- Also updates moving aliases like `ruby3.4-bookworm` (and `latest` for the default line)

Validation workflow:

- File: `.github/workflows/validate-base-image.yml`
- Runs on pull requests and only builds the base image (no push)

Required repository secrets:

- `DOCKERHUB_USERNAME`
- `DOCKERHUB_TOKEN`

Consumer component `Dockerfile` pattern. The component's `RUBY_VERSION` / `DISTRO` defaults choose the
base image; keep `RUBY_VERSION` in line with the component's `.ruby-version` (`test:testkit:init` fills
both in from `.ruby-version`, using bullseye for 3.2 and bookworm otherwise). Setting a non-empty
`TESTKIT_BASE_IMAGE` in the environment overrides it for `test:docker:*:container` runs.

```dockerfile
ARG RUBY_VERSION=3.4
ARG DISTRO=bookworm
ARG TESTKIT_BASE_IMAGE=ontoportal/testkit-base:ruby${RUBY_VERSION}-${DISTRO}
FROM ${TESTKIT_BASE_IMAGE}

WORKDIR /app
COPY Gemfile* *.gemspec ./
RUN bundle install --jobs 4 --retry 3
COPY . ./
CMD ["bundle", "exec", "rake"]
```

## Local Development

Initialize scaffold files before running docker tasks in this repo:

```bash
bundle exec rake test:testkit:init
```

If `Dockerfile` or `.ontoportal-testkit.yml` is missing, `test:docker:*` tasks will stop and remind you to run init.

```bash
cd ontoportal_testkit
bundle install
bundle exec rake -T
bundle exec rake test:docker:up:all
bundle exec rake test:docker:all:container
bundle exec rake "test:docker:down[all]"
```

### Faster Linux Docker test loop

By default, `test:docker:*:container` runs with `docker compose run --build`, which ensures a fresh image but adds rebuild overhead.
You can enable a faster dev loop with mounted source and cached gems using dedicated dev aliases:

```bash
bundle exec rake test:docker:fs:container:dev
bundle exec rake test:docker:all:container:dev
bundle exec rake "test:docker:shell:dev[fs]"
```

Dev aliases enable `OPTK_TEST_DOCKER_CONTAINER_DEV_MODE=1`, which implies:

- `OPTK_TEST_DOCKER_CONTAINER_BUILD=0` (skip `--build`)
- `OPTK_TEST_DOCKER_CONTAINER_MOUNT_WORKDIR=1` (mount current repo at `/app`)
- `OPTK_TEST_DOCKER_CONTAINER_BUNDLE_VOLUME=1` (named volume at `/usr/local/bundle`)

You can also set these flags independently if you only want part of the behavior.

### Container run hooks

Opt-in variables for `test:docker:<backend>:container` (and `test:docker:shell`). They let a tool that drives a
component's suite run it without copying the testkit's compose setup. With none of them set, nothing changes.

- `OPTK_TEST_DOCKER_PROJECT_SUFFIX` — appended to the compose project name (`<component>-fs-container-<suffix>`), so two
  runs of the same component and backend get separate stacks. Teardown then also removes the project's volumes and
  locally built test image (`down -v --rmi local`). It applies to every task that names a project, `up` and `down`
  included. The dev-mode bundle volume is not a project volume and is not removed.
- `OPTK_TEST_DOCKER_PASS_ENV` — comma-separated names of host variables to pass into the test container
  (`RUBYOPT,MY_OUTPUT_DIR`). Values are taken from the environment rake started with, before `bundle exec` adds
  its own `bundler/setup` to `RUBYOPT`, and reach compose through its environment as a bare `-e NAME`, so they don't
  show up in the echoed command. Unset names are skipped. `TEST` and `TESTOPTS` pass through without this.
- `OPTK_TEST_DOCKER_MOUNTS` — comma-separated extra bind mounts, `host:container[:ro|:rw]`. Relative host paths resolve
  against the component directory. Create host directories first, or Docker creates them owned by root.
- `OPTK_LOCAL_GEMS` — comma-separated `gem=/path/to/checkout` pairs: the container-mode counterpart of
  `bundle config local.<gem>`, which the container never sees (the base image sets `BUNDLE_APP_CONFIG`). Each checkout
  is mounted read-only at its host path, along with its git common dir when it is a worktree. Its path goes in
  `BUNDLE_LOCAL__<GEM>`, with `BUNDLE_DISABLE_LOCAL_BRANCH_CHECK=true` and git `safe.directory=*` (the files belong
  to the host user). As with `local.<gem>`, the Gemfile must source the gem from git, and bundler may write the
  checkout's revision into `Gemfile.lock`. A normal run leaves the host file alone because the image holds a copy. In dev mode the
  host file is mounted, so don't commit that change.

```bash
OPTK_LOCAL_GEMS=my_gem=$HOME/src/my_gem \
OPTK_TEST_DOCKER_PROJECT_SUFFIX=my-run \
TEST=test/test_something.rb \
bundle exec rake test:docker:fs:container
```

## Integration Smoke Test Against a Real Component

These integration smoke tasks are maintainer-focused for the `ontoportal_testkit` repo.
They are not loaded by default in consumer component repos via `require "ontoportal/testkit/tasks"`.

You can run an opt-in smoke test against a local component checkout (for example `goo`) using a temporary copy, so your original checkout is not modified:

```bash
OPTK_COMPONENT_PATH=../goo bundle exec rake test:testkit:integration:component
```

By default, this runs `test:docker:fs:container` in the temporary component copy.
You can override the task list:

```bash
OPTK_COMPONENT_PATH=../goo \
OPTK_INTEGRATION_RAKE_TASKS=test:docker:fs,test:docker:ag \
bundle exec rake test:testkit:integration:component
```

If the component is not yet compatible with your host Ruby test stack, keep it container-only:

```bash
OPTK_INTEGRATION_RAKE_TASKS=test:docker:fs:container \
bundle exec rake test:testkit:integration:goo
```

You can also run smoke tests directly against fresh component clones:

```bash
bundle exec rake test:testkit:integration:goo
bundle exec rake test:testkit:integration:ontologies_linked_data
bundle exec rake test:testkit:integration:ontologies_api
```

Or run all components listed in `.ontoportal-testkit.integration.yml`:

```bash
bundle exec rake test:testkit:integration:configured
```

Config example:

```yaml
repo_org: ncbo
components:
  - goo
  - ontologies_linked_data
  - ontologies_api
```

This file is intended for maintaining `ontoportal_testkit` itself.
It is not required for regular component usage of testkit tasks.

### Cross-stack: test a change against its dependents

When you change `ontologies_linked_data`, `goo` or `sparql-client`, run the components that depend on it against your checkout:

```bash
bundle exec rake test:testkit:integration:stack:ontologies_linked_data   # api, annotator, recommender, cron
bundle exec rake test:testkit:integration:stack:goo                      # OLD + the above
bundle exec rake test:testkit:integration:stack:sparql_client            # goo + all of the above
```

Each component is copied (sibling checkout under `../`, else cloned) into a tmpdir. The gem under test and this testkit are vendored into the copy under `.optk-overrides/` (their working trees: uncommitted edits and untracked, non-ignored files included), the copy's `Gemfile` entries are rewritten to `path:` sources, and the copy's tests run. The walk prints where each overridden gem loads from and fails the component if it isn't the vendored copy. A component is **skipped**, not failed, when it isn't on the testkit yet or doesn't source the gem from git (the override can't reach it); the summary lists passed, failed and skipped separately, and a run where everything was skipped fails.

Env vars, with `<KEY>` = `OLD`, `GOO` or `SPARQL_CLIENT`:

- `OPTK_<KEY>_PATH` — checkout of the gem under test (default: sibling `../<gem>`)
- `OPTK_<KEY>_REPO_BRANCH` / `OPTK_<KEY>_REPO_REF` / `OPTK_<KEY>_REPO_URL` — clone a branch or SHA instead
- `OPTK_<KEY>_COMPONENTS` — comma-separated walk, overriding the default list (the libraries above the gem in `StackWalk::TARGETS`, then `StackWalk::APPS`)
- `OPTK_<OTHER_KEY>_PATH` (or `_REPO_BRANCH` / `_REPO_REF` / `_REPO_URL`) — also override another stack gem, for a change that spans repos
- `OPTK_STACK_BASE`, `OPTK_INTEGRATION_RAKE_TASKS` (default `test:docker:fs:container`), `OPTK_INTEGRATION_FAIL_FAST`

Container tasks are the default: the vendored overrides are in the build context and the walk adds a `COPY .optk-overrides` line to the copy's rendered `Dockerfile`, so the image's `bundle install` uses them, and no host ports are bound, so the walk can run beside other test stacks. Host tasks (`test:docker:<backend>`) also work but bind the backends' usual host ports (6379, 8983, 9000, ...). Either way the host runs `bundle install` for each component, since the rake tasks that drive Docker run there.

```bash
OPTK_OLD_REPO_BRANCH=my-feature \
OPTK_INTEGRATION_RAKE_TASKS=test:docker:fs:container,test:docker:ag:container \
bundle exec rake test:testkit:integration:stack:ontologies_linked_data
```

Optional clone controls:

- `OPTK_COMPONENT_REPO_ORG` (default: `ncbo`; for example set to `agroportal`)
- `OPTK_COMPONENT_REPO_URL` (explicit URL override; if set, takes precedence over org/repo naming)
- `OPTK_COMPONENT_REPO_REF` (branch/tag/commit to checkout; takes precedence)
- `OPTK_COMPONENT_REPO_BRANCH` (branch name to checkout when `OPTK_COMPONENT_REPO_REF` is not set)

Example using a branch:

```bash
OPTK_COMPONENT_REPO_ORG=agroportal \
OPTK_COMPONENT_REPO_BRANCH=my-feature-branch \
bundle exec rake test:testkit:integration:goo
```
