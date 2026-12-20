Rails.application.routes.draw do
  get "up" => "rails/health#show", as: :rails_health_check
  resources :quotes, only: %i[index update] do
    post :approve, on: :member
    post :reject, on: :member
  end
end
