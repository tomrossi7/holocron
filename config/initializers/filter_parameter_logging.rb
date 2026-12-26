# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc
]

# What an assistant asks the MCP server can hold private financial details. Doorkeeper filters the
# authorization code and the tokens, but not the PKCE verifier that's sent with the code.
Rails.application.config.filter_parameters += [ "params.arguments", :code_verifier ]
