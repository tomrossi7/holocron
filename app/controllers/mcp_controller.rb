# The MCP server: one address where a connected assistant lists the read tools and calls them.
class McpController < ActionController::API
  URL = "#{Rails.configuration.x.url}/mcp"
  METADATA_URL = "#{Rails.configuration.x.url}/.well-known/oauth-protected-resource/mcp"

  # The gem answers a failed tool call itself, so the error never reaches the Rails error reporter on its own.
  # The log gets where it broke but not the message, which can quote what was asked, as a failed query does.
  CONFIGURATION = MCP::Configuration.new(exception_reporter: ->(exception, _context) do
    unless exception.is_a?(MCP::Server::RequestHandlerError)
      Rails.logger.error([ "#{exception.class} in an MCP tool", *Rails.backtrace_cleaner.clean(exception.backtrace.to_a) ].join("\n  "))
      Rails.error.report(exception, handled: false, source: "mcp")
    end
  end)

  before_action :authenticate, only: :handle
  rate_limit to: 60, within: 1.minute, by: -> { doorkeeper_token.id }, only: :handle
  # Queries can hold private financial details, so they aren't logged, as in bin/holocron.
  around_action(only: :handle) { |_controller, action| ActiveRecord::Base.logger.silence(&action) }

  def handle
    server = MCP::Server.new(name: "holocron", title: "Holocron", instructions: McpTools::INSTRUCTIONS,
      tools: McpTools::ALL, server_context: { answers: Answers.new(books) }, configuration: CONFIGURATION)
    transport = MCP::Server::Transports::StreamableHTTPTransport.new(server,
      stateless: true, serve_subscriptions_listen: false, allowed_hosts: [ URI(URL).host ])

    status, headers, body = transport.handle_request(request)
    response.headers.merge!(headers)
    render body: body.first, status:
  end

  # Where an MCP client learns which server signs people in (RFC 9728).
  def protected_resource
    render json: { resource: URL, authorization_servers: [ Rails.configuration.x.url ],
      scopes_supported: Doorkeeper.config.scopes.to_a, bearer_methods_supported: [ "header" ] }
  end

  private
    # Every login reads every book. The tools find a book only among these, so memberships narrow them here.
    def books = Book.all

    # A token counts only if it was issued for this address.
    def authenticate
      return if doorkeeper_token&.acceptable?(:read) && doorkeeper_token.resource == URL

      response.headers["WWW-Authenticate"] = %(Bearer resource_metadata="#{METADATA_URL}")
      head :unauthorized
    end
end
