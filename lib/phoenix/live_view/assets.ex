defmodule Phoenix.LiveView.Assets do
  @moduledoc false

  @js_path Path.join(__DIR__, "assets/lv.js")
  @external_resource @js_path
  @lv_js File.read!(@js_path)

  def lv_js, do: @lv_js
end
