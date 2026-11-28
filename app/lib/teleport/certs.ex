defmodule Teleport.Certs do
  @moduledoc """
  The CA certificates TLS to the signaling Worker verifies against:
  castore's Mozilla bundle, decoded at compile time. Android has no system
  bundle at a path OTP reads, and on device a dependency's `priv/` isn't
  where `Application.app_dir/2` points, so the certificates travel inside
  this module.
  """

  @external_resource CAStore.file_path()

  @cacerts for {:Certificate, der, :not_encrypted} <-
                 :public_key.pem_decode(File.read!(CAStore.file_path())),
               do: der

  @doc "DER-encoded CA certificates, for `:ssl`'s `cacerts:` option."
  @spec cacerts() :: [binary()]
  def cacerts, do: @cacerts
end
