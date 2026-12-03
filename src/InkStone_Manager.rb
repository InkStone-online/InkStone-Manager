# encoding: UTF-8
require 'sketchup.rb'
require 'extensions.rb'

Sketchup.require 'InkStone_Manager/Ink_loader'

ext_details = InkStone.get_extension_details

extension = SketchupExtension.new(
  ext_details[:plugin_name], 
  ext_details[:loader_file]
)

extension.creator = ext_details[:creator]
extension.version = ext_details[:version]
extension.copyright = ext_details[:copyright]
extension.description = ext_details[:description]

Sketchup.register_extension(extension, true)

# 青砚集 插件管理器
