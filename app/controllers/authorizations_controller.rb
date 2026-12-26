# Doorkeeper's page that asks a signed-in user to let an assistant connect.
class AuthorizationsController < Doorkeeper::AuthorizationsController
  # A signed-in user can name any https URL as an assistant, and a web thread waits up to ten seconds while its
  # document is fetched. One that fails isn't cached, so every retry fetches again. Connecting takes about three
  # requests, so ten a minute leaves room without letting one address keep the web threads busy.
  rate_limit to: 10, within: 1.minute

  # Two requests can arrive at once from an assistant this server hasn't seen. Doorkeeper 6.0.0 has the one that
  # loses look again for the row the other stored, but through the query cache, which still says there's none.
  around_action { |_controller, action| ActiveRecord::Base.uncached(&action) }
end
