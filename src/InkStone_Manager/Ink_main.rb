# ==============================================================================
# 核心依赖加载 (Core Dependency Loading)
# ==============================================================================

# --- 核心 SketchUp 依赖 (通常无需检查，因为 SU 启动时已加载，但保留习惯用法) ---
Sketchup.require 'sketchup'

# --- 标准库加载 (使用防御性包裹) ---

# 1. FileUtils
unless defined?(FileUtils)
  require 'fileutils' 
end

# 2. JSON
unless defined?(JSON)
  require 'json'
end

# 3. SecureRandom
unless defined?(SecureRandom)
  require 'securerandom'
end

# 4. Base64
unless defined?(Base64)
  require 'base64'
end

# 5. Time
# 注意: Time 类是 Ruby 核心类，一直存在。
# 但 require 'time' 会给 Time 类增加 parse 等扩展方法。
# 通常这个库非常安全，直接 require 即可，或者检查扩展方法是否存在。
unless Time.respond_to?(:parse)
  require 'time'
end

# 6. Set
unless defined?(Set)
  require 'set'
end

# 7. Tmpdir (扩展了 Dir 类)
unless Dir.respond_to?(:mktmpdir)
  require 'tmpdir'
end

# 8. Digest
unless defined?(Digest)
  require 'digest'
end

# --- 智能加载第三方库：SQLite3 (按平台、SketchUp 版本与内置 Ruby 版本匹配) ---
# 支持说明：
# - Windows (已内置驱动)：
# - SketchUp 2022 - 2023 (Ruby 2.7, x64-mingw32) -> vendor/sqlite3-1.6.9-x64-mingw32
# - SketchUp 2024 - 2026 (Ruby 3.2, x64-mingw-ucrt) -> vendor/sqlite3-2.10.2-x64-mingw-ucrt
# - SketchUp 2027+ (Ruby 3.4+, x64-mingw-ucrt) -> vendor/sqlite3-2.10.2-x64-mingw-ucrt
# - macOS (本体支持 macOS，但本仓库未预置 macOS 平台的 sqlite3 原生驱动)：
#   - 如需在 macOS 上运行，请根据本机芯片架构 (arm64-darwin / x86_64-darwin) 与
#     SketchUp 内置 Ruby 版本 (SU2022-2023: Ruby 2.7；SU2024-2026: Ruby 3.2；SU2027: Ruby 3.4)
#     自行下载对应预编译版 sqlite3 gem 并解压放置到 InkStone_Manager/vendor/ 目录，
#     本加载器将按平台与 Ruby 版本自动识别加载。详见 README.md。
lib_dir = File.dirname(__FILE__)
$LOAD_PATH.unshift(lib_dir) unless $LOAD_PATH.include?(lib_dir)

vendor_path = File.expand_path(File.join(lib_dir, 'vendor'))

su_version_string = Sketchup.version
su_major_version = su_version_string.to_i
ruby_platform_string = RUBY_PLATFORM.downcase
ruby_minor_version = RUBY_VERSION[/\A\d+\.\d+/]

is_windows = ruby_platform_string.include?('mingw') || ruby_platform_string.include?('mswin')
is_macos = ruby_platform_string.include?('darwin')

find_matching_sqlite3_dir = lambda do |platform_patterns, native_ext|
  candidates = []
  platform_patterns.each do |pattern|
    candidates.concat(Dir.glob(File.join(vendor_path, pattern)).select { |p| Dir.exist?(p) })
  end
  candidates.uniq!
  sorted = candidates.sort_by { |d| File.basename(d).scan(/\d+/).map(&:to_i) }.reverse

  # 优先精确匹配包含当前 Ruby 次版本原生驱动（如 lib/sqlite3/3.4/sqlite3_native.so）的目录
  matched = sorted.find do |dir|
    File.exist?(File.join(dir, 'lib', 'sqlite3', ruby_minor_version, "sqlite3_native.#{native_ext}")) ||
      File.exist?(File.join(dir, 'lib', 'sqlite3', "sqlite3_native.#{native_ext}"))
  end
  matched || sorted.first
end

target_gem_dir = nil

if is_macos
  # 保留按架构与 Ruby 版本加载 macOS sqlite3 的逻辑（支持 SU 2022-2027+）
  mac_arch_patterns = if ruby_platform_string.include?('arm64') || ruby_platform_string.include?('aarch64')
                        ['sqlite3-*-arm64-darwin*', 'sqlite3-arm64-darwin*']
                      else
                        ['sqlite3-*-x86_64-darwin*', 'sqlite3-x86_64-darwin*']
                      end
  target_gem_dir = find_matching_sqlite3_dir.call(mac_arch_patterns, 'bundle')
elsif is_windows
  if su_major_version >= 24 || ruby_minor_version.to_f >= 3.1
    # SketchUp 2024-2026 (Ruby 3.2) 与 SketchUp 2027 (Ruby 3.4+) 均使用 x64-mingw-ucrt
    target_gem_dir = find_matching_sqlite3_dir.call(['sqlite3-*-x64-mingw-ucrt*', 'sqlite3-x64-mingw-ucrt*'], 'so')
  elsif su_major_version >= 22
    # SketchUp 2022-2023 (Ruby 2.7) 使用 x64-mingw32
    target_gem_dir = find_matching_sqlite3_dir.call(['sqlite3-*-x64-mingw32*', 'sqlite3-x64-mingw32*'], 'so')
  end
end

if target_gem_dir && Dir.exist?(target_gem_dir)
  gem_lib_path = File.join(target_gem_dir, 'lib')
  $LOAD_PATH.unshift(gem_lib_path) unless $LOAD_PATH.include?(gem_lib_path)
else
  if is_macos
    UI.messagebox(
      "错误：未找到适配当前 macOS 环境的 sqlite3 数据库驱动。\n\n" \
      "当前环境：SketchUp #{su_version_string} / Ruby #{RUBY_VERSION} (#{RUBY_PLATFORM})\n" \
      "青砚集本体支持 macOS，但开源发布包未预置 macOS 平台的 sqlite3 原生驱动。\n" \
      "请参考 README.md 说明，自行下载对应芯片架构与 Ruby 版本的 sqlite3 gem 并解压至：\n#{vendor_path}"
    )
  else
    UI.messagebox(
      "错误：青砚集未能为当前 SketchUp 版本找到兼容的 sqlite3 数据库驱动。\n" \
      "当前环境：SketchUp #{su_version_string} / Ruby #{RUBY_VERSION} (#{RUBY_PLATFORM})"
    )
  end
end

begin
  require 'sqlite3'
rescue LoadError => e
  puts "InkStone ERROR: Failed to load 'sqlite3': #{e.message}"
  UI.messagebox("错误：青砚集加载核心数据库失败，插件无法正常工作。\n错误信息: #{e.message}")
end

# --- 智能加载依赖项：InkZip (隔离版) ---
# 只有在内存中尚未定义 InkZip 时才进行加载
unless defined?(InkZip)
  begin
    # 尝试直接加载，假设路径已在环境配置中
    require 'inkzip'
    puts "青砚集：InkZip 库已成功加载。"
  rescue LoadError
    begin
      # 定位 vendored InkZip 的 lib 目录
      # 插件目录结构：插件根目录/vendor/rubyzip-2.4.1/lib/inkzip.rb
      vendor_path = File.expand_path(File.join(File.dirname(__FILE__), 'vendor'))
      
      # 指向 vendored InkZip 的 lib 目录
      inkzip_lib_path = File.join(vendor_path, 'rubyzip-2.4.1', 'lib')
      
      # 将该目录加入到 Ruby 的搜索路径中
      unless $LOAD_PATH.include?(inkzip_lib_path)
        $LOAD_PATH.unshift(inkzip_lib_path)
      end
      
      # 加载入口文件
      require 'inkzip'
      puts "青砚集：InkZip 库已成功加载。"
    rescue LoadError => e
      UI.messagebox("错误: 青砚集无法加载核心解压库 (rubyzip). 插件的核心安装功能和导入/导出功能将受限.")
    end
  end
end

# 加载 hanzi_to_pinyin (拼音搜索功能)
begin
  # 注意：这里的 require 名称是根据 gem 的规范来的
  require 'hanzi_to_pinyin'
rescue LoadError
  begin
    vendor_path = File.expand_path(File.join(File.dirname(__FILE__), 'vendor'))
    # 指向 vendored hanzi_to_pinyin 的 lib 目录
    hanzi_lib_path = File.join(vendor_path, 'hanzi_to_pinyin-2.0.1', 'lib')
    $LOAD_PATH.unshift(hanzi_lib_path) unless $LOAD_PATH.include?(hanzi_lib_path)
    require 'hanzi_to_pinyin'
  rescue LoadError
    UI.messagebox("错误：青砚集无法加载核心拼音转换库 (hanzi_to_pinyin)。拼音搜索功能将不可用。")
  end
end

# --- 插件自有模块 (Plugin's Own Modules) ---
# 按照从基础模块到核心模块的顺序加载

# 1. 纯数据或无依赖的工具模块
Sketchup.require 'Ink_about'
Sketchup.require 'Ink_config'
Sketchup.require 'Ink_sandbox'

# 2. 核心管理器 (被其他模块依赖)

Sketchup.require 'Ink_winresetter'

# 3. 依赖于核心管理器的模块

Sketchup.require 'Ink_dialog'

module InkStone
  module PluginsManager
    VERSION = InkStone.get_extension_details[:version]

    # ==========================================================================
    # 对外开放的本地热启动与元数据 API 默认值（默认关闭）
    # 说明：
    # - 现已在“设置 -> 功能 -> 对外提供本地 API 接口”中提供开关（默认关闭）。
    # - 开启后，本机其他兼容 SketchUp 扩展可调用本模块提供的元数据读取与热加载 API。
    # ==========================================================================
    EXTERNAL_API_ENABLED = false

    # 使用类变量和类方法来管理插件的加载状态和UI元素，确保单例模式。
    class << self
      def external_api_enabled?
        return true if EXTERNAL_API_ENABLED == true
        return false unless @controller

        config_manager = @controller.instance_variable_get(:@config_manager)
        return false unless config_manager

        settings = config_manager.load_settings
        settings[:externalApiEnabled] == true
      rescue
        false
      end
      
      # 动态部署前置拦截器机制
      def deploy_ui_catcher_if_needed
        # 1. 统一定义当前所需的目标版本号，日后升级只需修改此处
        target_version = '0.6.0' 

        plugins_root = Sketchup.find_support_file('Plugins')
        catcher_name = '!_ink_start_helper.rb'
        catcher_disabled_name = '!_ink_start_helper.rb!'

        catcher_path = File.join(plugins_root, catcher_name)
        catcher_disabled_path = File.join(plugins_root, catcher_disabled_name)

        # 2. 寻找当前存在的文件（无论是正常状态还是被重命名的禁用状态）
        existing_file = File.exist?(catcher_path) ? catcher_path : (File.exist?(catcher_disabled_path) ? catcher_disabled_path : nil)

        needs_update = true

        # 3. 版本检测逻辑
        if existing_file
          begin
            # 读取现有文件内容
            content = File.read(existing_file, encoding: 'UTF-8')
            # 使用正则匹配形如 ext.version = '0.5.0'
            if content =~ /ext\.version\s*=\s*['"]([^'"]+)['"]/
              current_version = $1
              # 如果版本号完全一致，说明无需更新
              needs_update = false if current_version == target_version
            end
          rescue => e
            puts "InkStone: 读取旧版 StartHelper 失败，将尝试覆盖: #{e.message}"
          end
        end

        # 如果版本一致，直接跳过后续的生成流程
        return unless needs_update

        # 4. 清理旧版本文件
        [catcher_path, catcher_disabled_path].each do |path|
          if File.exist?(path)
            begin
              File.delete(path)
            rescue Errno::EACCES => e
              # Windows 下偶尔会被占用，如果删除失败，后续的 'w' 模式写入也能强制覆盖
              puts "InkStone: 无法删除 #{path} (可能文件被占用)，将尝试直接覆盖写入。"
            end
          end
        end

        # 5. 生成新代码（注意这里使用了 VERSION_PLACEHOLDER 占位符）
        catcher_code_template = <<~'RUBY'
          # encoding: utf-8
          require 'sketchup.rb'
          
          module InkStone
            module UICatcher
              @captured_toolbars = {}
              @menu_tree = []
              @is_active = true
              @setup_done = false
          
              # 1. 在模块首次加载时，立即抓取并冻结 SketchUp 的原生底层方法
              # 这样做可以防止后续其他插件的 alias_method 将原生方法破坏
              unless defined?(ORIGINAL_METHODS)
                ORIGINAL_METHODS = {
                  toolbar_new: ::UI::Toolbar.method(:new),
                  ui_menu: ::UI.method(:menu),
                  menu_add_item: ::Sketchup::Menu.instance_method(:add_item),
                  menu_add_submenu: ::Sketchup::Menu.instance_method(:add_submenu)
                }
              end
          
              # 2. 拦截 Toolbar 的独立模块
              module ToolbarInterceptor
                def new(*args)
                  # 如果检测到循环嵌套调用，直接执行原生 C++ 方法破局
                  if Thread.current[:ink_toolbar_new_lock]
                    return ::InkStone::UICatcher::ORIGINAL_METHODS[:toolbar_new].call(*args)
                  end
                  
                  Thread.current[:ink_toolbar_new_lock] = true
                  begin
                    tb_instance = super(*args)
                    tb_name = args.first.to_s.dup.force_encoding('UTF-8')
                    ::InkStone::UICatcher.captured_toolbars[tb_name] = tb_instance
                    tb_instance
                  ensure
                    Thread.current[:ink_toolbar_new_lock] = false
                  end
                end
              end
          
              # 3. 拦截 UI.menu 的独立模块
              module UIInterceptor
                def menu(*args)
                  if Thread.current[:ink_ui_menu_lock]
                    return ::InkStone::UICatcher::ORIGINAL_METHODS[:ui_menu].call(*args)
                  end
          
                  Thread.current[:ink_ui_menu_lock] = true
                  begin
                    menu_obj = super(*args)
                    en_name = args.first.to_s.dup.force_encoding('UTF-8')
                    root_name = ::InkStone::UICatcher.get_root_name(en_name)
                    menu_obj.instance_variable_set(:@ink_menu_path, root_name)
                    menu_obj
                  ensure
                    Thread.current[:ink_ui_menu_lock] = false
                  end
                end
              end
          
              # 4. 拦截 Sketchup::Menu 的独立模块
              module MenuInterceptor
                def add_item(*args, &block)
                  if Thread.current[:ink_menu_add_item_lock]
                    # 重新绑定并执行未绑定的原生实例方法
                    return ::InkStone::UICatcher::ORIGINAL_METHODS[:menu_add_item].bind(self).call(*args, &block)
                  end
          
                  Thread.current[:ink_menu_add_item_lock] = true
                  begin
                    item_id = super(*args, &block)
          
                    if ::InkStone::UICatcher.is_active
                      parent_path = (self.instance_variable_get(:@ink_menu_path) || "未知路径").to_s.dup.force_encoding('UTF-8')
          
                      arg = args.first
                      item_name = ""
          
                      if arg.is_a?(::UI::Command)
                        item_name = (arg.menu_text || arg.tooltip || "Unnamed_Command_#{item_id}").to_s
                      else
                        item_name = arg.to_s
                      end
          
                      item_name = item_name.dup.force_encoding('UTF-8').gsub('&', '')
                      full_path = "#{parent_path} > #{item_name}"
                      ::InkStone::UICatcher.menu_tree << { path: full_path, type: :item }
                    end
          
                    item_id
                  ensure
                    Thread.current[:ink_menu_add_item_lock] = false
                  end
                end
          
                def add_submenu(*args)
                  if Thread.current[:ink_menu_add_submenu_lock]
                    return ::InkStone::UICatcher::ORIGINAL_METHODS[:menu_add_submenu].bind(self).call(*args)
                  end
          
                  Thread.current[:ink_menu_add_submenu_lock] = true
                  begin
                    sub_menu = super(*args)
          
                    if ::InkStone::UICatcher.is_active
                      parent_path = (self.instance_variable_get(:@ink_menu_path) || "未知路径").to_s.dup.force_encoding('UTF-8')
                      
                      sub_name = args.first.to_s.dup.force_encoding('UTF-8').gsub('&', '')
                      full_path = "#{parent_path} > #{sub_name}"
          
                      sub_menu.instance_variable_set(:@ink_menu_path, full_path)
                      ::InkStone::UICatcher.menu_tree << { path: full_path, type: :submenu }
                    end
          
                    sub_menu
                  ensure
                    Thread.current[:ink_menu_add_submenu_lock] = false
                  end
                end
              end
          
              class << self
                attr_reader :captured_toolbars, :menu_tree
                attr_accessor :is_active
          
                def setup
                  return if @setup_done
          
                  ::UI::Toolbar.singleton_class.prepend(ToolbarInterceptor)
                  ::UI.singleton_class.prepend(UIInterceptor)
                  ::Sketchup::Menu.prepend(MenuInterceptor)
          
                  @setup_done = true
                end
          
                def get_root_name(en_name)
                  {
                    "File"        => "文件(F)",
                    "Edit"        => "编辑(E)",
                    "View"        => "视图(V)",
                    "Camera"      => "相机(C)",
                    "Draw"        => "绘图(R)",
                    "Tools"       => "工具(T)",
                    "Tool"        => "工具(T)",
                    "Window"      => "窗口(W)",
                    "Windows"     => "窗口(W)",
                    "Plugins"     => "扩展程序 (x)",
                    "Extension"   => "扩展程序 (x)",
                    "Extensions"  => "扩展程序 (x)",
                    "Help"        => "帮助(H)"
                  }[en_name] || en_name
                end
              end
              
              setup
            end
          end
          
          unless file_loaded?(__FILE__)
            ext = SketchupExtension.new('! InkStone StartHelper', __FILE__)
            ext.description = '青砚集数据检测助手,用于获取第三方插件的注册信息,解决各种的数据检测问题.请勿禁用.'
            ext.version     = 'VERSION_PLACEHOLDER'
            ext.creator     = '青砚工作室'
            ext.copyright   = '2024-2026 InkStone Studio (MIT License)'
            
            Sketchup.register_extension(ext, true)
            file_loaded(__FILE__)
          end
        RUBY

        # 将占位符替换为我们顶部定义的目标版本号
        catcher_code = catcher_code_template.gsub('VERSION_PLACEHOLDER', target_version)

        # 6. 写入新文件并加载
        begin
          File.open(catcher_path, "w:UTF-8") do |f|
            f.write(catcher_code)
          end
          Sketchup.require(catcher_path)
        rescue => e
          puts "InkStone StartHelper Deploy Error: #{e.message}"
        end
      end

      # 插件启动方法，负责初始化所有内容
      def startup
        # 如果插件被重复加载（例如在开发过程中），先清理旧的UI元素，防止重复。
        cleanup_ui if @loaded
        
        # 在所有繁重逻辑和定时器开始前，先部署前置拦截器
        deploy_ui_catcher_if_needed
        
        # 使用 timer 0 推迟执行
        # 这确保了 SketchUp 已完成启动序列，且所有 DLL 都已就绪
        UI.start_timer(0, false) do
          init_plugin_logic
        end
        # 标记为已加载，防止重复初始化
        @loaded = true
      end

      def init_plugin_logic
        # 核心防崩溃机制：在加载大文件前禁用 GC
        GC.disable 
        begin
          Sketchup.require 'Ink_controller'
          Sketchup.require 'Ink_packer'
        ensure
          GC.enable
        end
        
        # 实例化主控制器
        @controller = Controller.new
        
        # 执行启动清理任务
        cleanup_after_restart
      
        # 创建UI命令
        cmd = UI::Command.new('Ink 青砚集') { @controller.show_main_dialog }
        cmd.tooltip = 'Ink 青砚集'
        cmd.status_bar_text = '管理您的插件工作集'
        
        # 为命令设置图标
        icon_path = File.join(__dir__, 'ICON', 'ICON_InkStoneManager.svg')
        if File.exist?(icon_path)
          cmd.small_icon = icon_path
          cmd.large_icon = icon_path
        end
      
        @menu_item = UI.menu('Extensions').add_item(cmd)
      
        # 为'重置所有窗口'创建命令并设置图标
        cmd_reset = UI::Command.new('Ink 重置所有窗口') {
          InkStone::WindowResetter.reset_dialog_positions
        }
        cmd_reset.tooltip = '重置插件窗口位置'
        cmd_reset.status_bar_text = '寻找屏幕外无法显示的窗口并将其移动回默认屏幕'
      
        reset_icon_path = File.join(__dir__, 'ICON', 'ICON_WindowResetter.svg')
        if File.exist?(reset_icon_path)
          cmd_reset.small_icon = reset_icon_path
          cmd_reset.large_icon = reset_icon_path
        end
      
        @menu_item_reset = UI.menu('Window').add_item(cmd_reset)
      
        # 创建并显示工具栏
        toolbar = UI::Toolbar.new('Ink 青砚集')
        toolbar.add_item(cmd)
        toolbar.restore unless @loaded
        
        # 保存对UI元素的引用
        @cmd = cmd
        @cmd_reset = cmd_reset
        @toolbar = toolbar
      end

      def cleanup_after_restart
        begin
          if @controller
            config_manager = @controller.instance_variable_get(:@config_manager)
            if config_manager
              trash_path = File.join(config_manager.plugins_path, ".trash")
              if Dir.exist?(trash_path)
                FileUtils.rm_rf(Dir.glob("#{trash_path}/*"))
              end
            end
          end
        rescue => e
        end
      end

      def cleanup_ui
        UI.menu('Extensions').remove_item(@menu_item) if @menu_item
        @toolbar.remove_item(@cmd) if @toolbar && @cmd
      end

      def ensure_plugin_loaded_by_toolbar(toolbar_name)
        return false unless external_api_enabled?
        return false unless @controller && @controller.respond_to?(:load_plugin_by_toolbar)
        return @controller.load_plugin_by_toolbar(toolbar_name)
      end

      def load_plugins_on_startup
        return unless @controller
        
        begin
          config_manager = @controller.instance_variable_get(:@config_manager)
          return unless config_manager
          
          db = config_manager.instance_variable_get(:@db)
          return unless db

          boxes_to_load = db.execute("SELECT id FROM boxes WHERE type = 'sandbox' AND load_on_startup = 1")
          return if boxes_to_load.empty?

          all_sandbox_ids = db.execute("SELECT id FROM boxes WHERE type = 'sandbox'").map { |row| row['id'] }
          all_sandbox_ids.each do |box_id|
            path = config_manager.get_box_path(box_id)
            $LOAD_PATH.unshift(path) unless $LOAD_PATH.include?(path)
          end

          loaded_scripts = Set.new
          boxes_to_load.each do |box_row|
            box_id = box_row['id']
            box_path = config_manager.get_box_path(box_id)

            plugins_in_box = db.execute("SELECT * FROM shortcuts WHERE box_id = ?", box_id)

            plugins_in_box.each do |plugin_info|
              display_data = JSON.parse(plugin_info['display_info']) rescue {}

              (display_data['root_items'] || []).each do |item|
                if item.end_with?('.rb', '.rbs', '.rbe')
                  full_loader_path = File.join(box_path, item)
                  next if loaded_scripts.include?(full_loader_path)
                  next unless File.exist?(full_loader_path)

                  begin
                    Sketchup.require(full_loader_path)
                    loaded_scripts.add(full_loader_path)
                  rescue => e
                  end
                end
              end
            end
          end
        rescue SQLite3::Exception => e
        rescue => e
        end
      end

      def get_all_managed_toolbars_map
        return {} unless external_api_enabled?
        return {} unless @controller
        @controller.get_all_managed_toolbars_map
      end

      def get_all_plugins_registry
        return {} unless external_api_enabled?
        return {} unless @controller
        @controller.get_all_plugins_registry
      end
      
      def load_plugin_by_script(loader_script_name)
        return false unless external_api_enabled?
        return false unless @controller
        @controller.load_plugin_by_script(loader_script_name)
      end
            
      def load_plugin_by_toolbar(name)
        return false unless external_api_enabled?
        return false unless @controller
        @controller.load_plugin_by_toolbar(name)
      end

      # [对外 API] 状态控制：允许外部插件控制管理器的插件启用/禁用状态
      def toggle_managed_plugin_state(script_name, is_enabled)
        return false unless external_api_enabled?
        return false unless @controller
        
        plugins_root = Sketchup.find_support_file('Plugins')
        absolute_script_path = File.join(plugins_root, script_name)
        @controller.toggle_root_plugin_enabled(absolute_script_path, is_enabled, suppress_prompt: true)
        
        true
      end

      # [对外 API] 动作系统：接管由管理器纳管命令的懒加载与执行闭环
      def execute_managed_command(unique_id)
        return false unless external_api_enabled?
        return false unless @controller
        @controller.execute_captured_command(unique_id)
        true
      end
      
    end

    # 当此文件被加载时，立即执行启动逻辑
    startup
  end
end
