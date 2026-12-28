defmodule Campaign.Loader do
  def ensure, do: :code.ensure_loaded(:gla_loader_sample)
  def start, do: :code_server.start_link([~c"/", :interactive])
end
