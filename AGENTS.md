# Repository instructions

- PRs are unavailable; the normal workflow is to commit and push directly to `main`.
- `vendor/agent_inbox.rb` and `vendor/agent_inbox_test.rb` are shared across `herdr-artifact-inbox`, `herdr-gh-inbox`, `herdr-proc-inbox`, and `herdr-slack-inbox`; bump `VERSION` and synchronize both files when changing them.
- Use Ruby 3.4+ via rbenv to run `RBENV_VERSION=3.4.4 rbenv exec ruby -w vendor/agent_inbox_test.rb` and `RBENV_VERSION=3.4.4 rbenv exec ruby -w test/inbox_test.rb`.
