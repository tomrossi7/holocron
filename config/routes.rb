Rails.application.routes.draw do
  root "sessions#show"
  resource :session, only: %i[ new create destroy ]

  use_doorkeeper do
    controllers authorizations: "authorizations"
    skip_controllers :applications, :authorized_applications, :token_info
  end

  match "mcp", to: "mcp#handle", via: %i[ get post ]
  get ".well-known/oauth-protected-resource(/mcp)", to: "mcp#protected_resource"

  # Reveal health status on /up that returns 200 if the app boots with no exceptions, otherwise 500.
  # Can be used by load balancers and uptime monitors to verify that the app is live.
  get "up" => "rails/health#show", as: :rails_health_check
end
