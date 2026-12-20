# Ridgeline Quote Approvals

Minimal Rails 8.1 API with SQLite and Minitest. Use the Ruby version in
`.ruby-version`.

```sh
bundle install
bin/rails db:prepare
bin/rails test
bin/rails server
```

Check the running application with `curl -i http://localhost:3000/up`.
The built-in Rails health check is the only configured route.
