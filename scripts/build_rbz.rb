# encoding: UTF-8
# 跨平台 .rbz 打包脚本（使用项目内置的 InkZip，无需额外安装任何 gem）
#
# 用法：
#   ruby scripts/build_rbz.rb
#   ruby scripts/build_rbz.rb path/to/custom_output.rbz

require 'fileutils'

ROOT_DIR = File.expand_path('..', __dir__)
SRC_DIR  = File.join(ROOT_DIR, 'src')

inkzip_lib = File.join(SRC_DIR, 'InkStone_Manager', 'vendor', 'rubyzip-2.4.1', 'lib')
$LOAD_PATH.unshift(inkzip_lib) unless $LOAD_PATH.include?(inkzip_lib)
require 'inkzip'

loader_path = File.join(SRC_DIR, 'InkStone_Manager', 'Ink_loader.rb')
loader_content = File.read(loader_path, encoding: 'UTF-8')
version = loader_content[/version:\s*["']([^"']+)["']/, 1] || '0.0.0'

output_path = if ARGV[0] && !ARGV[0].strip.empty?
                File.expand_path(ARGV[0])
              else
                File.join(ROOT_DIR, 'dist', "InkStone_Manager_v#{version}.rbz")
              end

FileUtils.mkdir_p(File.dirname(output_path))
FileUtils.rm_f(output_path)

InkZip.unicode_names = true if InkZip.respond_to?(:unicode_names=)
InkZip.force_entry_names_encoding = 'UTF-8' if InkZip.respond_to?(:force_entry_names_encoding=)

entries_count = 0
InkZip::File.open(output_path, create: true) do |zipfile|
  root_rb = File.join(SRC_DIR, 'InkStone_Manager.rb')
  raise "Missing entry file: #{root_rb}" unless File.exist?(root_rb)
  zipfile.add('InkStone_Manager.rb', root_rb)
  entries_count += 1

  plugin_dir = File.join(SRC_DIR, 'InkStone_Manager')
  raise "Missing plugin directory: #{plugin_dir}" unless Dir.exist?(plugin_dir)

  Dir.glob(File.join(plugin_dir, '**', '*'), File::FNM_DOTMATCH).sort.each do |file_path|
    next if File.directory?(file_path)
    base = File.basename(file_path)
    next if base == '.' || base == '..' || base == '.DS_Store' || base == 'Thumbs.db'

    rel_path = file_path.sub(%r{\A#{Regexp.escape(SRC_DIR)}[/\\]}, '').tr('\\', '/')
    zipfile.add(rel_path, file_path)
    entries_count += 1
  end
end

size_mb = (File.size(output_path).to_f / (1024 * 1024)).round(2)
puts "Build succeeded!"
puts "  Version : v#{version}"
puts "  Files   : #{entries_count}"
puts "  Size    : #{size_mb} MB"
puts "  Output  : #{output_path}"
