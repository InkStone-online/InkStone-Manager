# encoding: UTF-8
module InkStone

  def self.get_extension_details
    details = {
      plugin_name: "InkStone 青砚集开源版",
      loader_file: File.join(__dir__, "Ink_main"),
      version: "0.6.0",
      description: "青砚 SketchUp 管理器 本地开源版 (Open Source Edition).",
      creator: "青砚工作室",
      copyright: "2024-2026 InkStone Studio (MIT License)"
    }
    return details
  end

end
