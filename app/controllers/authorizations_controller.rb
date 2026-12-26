# Doorkeeper's page that asks a signed-in user to let an assistant connect.
class AuthorizationsController < Doorkeeper::AuthorizationsController
  # A signed-in user can name any https URL as an assistant, and a web thread waits up to ten seconds while its
  # document is fetched. One that fails isn't cached, so every retry fetches again. Connecting takes about three
  # requests, so ten a minute leaves room without letting one address keep the web threads busy.
  rate_limit to: 10, within: 1.minute
end
