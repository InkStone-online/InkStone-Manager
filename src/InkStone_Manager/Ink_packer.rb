module InkStone
  module PluginsManager
    # ==============================================================================
    # ** 本地 RBZ 解包与沙箱安装器 (Packer) **
    #
    # 职责:
    # - 负责本地 .rbz 插件包解压、冲突检测与沙箱安装记录。
    # ==============================================================================
    class Packer
      def initialize(config_manager, toolbar_sandbox)
        @config_manager = config_manager
        @toolbar_sandbox = toolbar_sandbox
      end

      # 完整的 install_rbz_into_sandbox 方法
      def install_rbz_into_sandbox(rbz_path, box_id, original_filename = nil, options = {}, existing_plugin_id: nil, migrated_metadata: {})
        box_path = @config_manager.get_box_path(box_id)
        return [false, "目标沙箱不存在。", nil] unless Dir.exist?(box_path)

        root_items = []

        begin
          # --- 步骤 1: 解压 ---
          root_items = extract_rbz_and_get_root_items(rbz_path, box_path)
          return [false, "RBZ文件为空或无法解压。", nil] if root_items.empty?

          contained_plugins = []
          snapshot_before = @toolbar_sandbox.capture_current_commands
          extensions_before = Sketchup.extensions.to_a

          # --- 步骤 2: 加载脚本 & 条件捕获 ---
          begin
            $LOAD_PATH.unshift(box_path) # 添加沙箱路径
            root_loader_scripts = root_items.select { |item| item.end_with?('.rb', '.rbs', '.rbe') && !item.include?('/') }

            root_loader_scripts.each do |loader_name|
              loader_path_in_sandbox = File.join(box_path, loader_name) # 构造完整路径
              next unless File.exist?(loader_path_in_sandbox) # 跳过不存在的文件

              new_extension = nil
              load_error = nil
              # --- 初始化工具栏变量 ---
              new_toolbars = []
              snapshot_after = snapshot_before # 默认等于上一次循环结束的状态

              # --- Block 1: 尝试加载脚本 & 条件捕获工具栏 ---
              begin
                is_first_load = Sketchup.require(loader_name) # 直接用 loader_name 加载

                # --- Extension 对象查找 (逻辑不变) ---
                if is_first_load
                  extensions_after = Sketchup.extensions.to_a
                  new_extension = (extensions_after - extensions_before).first
                else
                  # 对于沙箱内加载，通过 @extension_path 查找可能不准确，优先使用 @path
                  new_extension = Sketchup.extensions.find do |ext|
                     ext_path = ext.instance_variable_get(:@extension_path) || ext.instance_variable_get(:@path)
                     File.basename(ext_path) == loader_name if ext_path # 比较文件名
                  end
                  # 如果还是找不到，可以尝试用完整路径比较（但可能因 $LOAD_PATH 而变化）
                  new_extension ||= Sketchup.extensions.find { |ext| ext.instance_variable_get(:@extension_path) == loader_path_in_sandbox }
                end
                extensions_before = Sketchup.extensions.to_a # 始终更新

                # --- 条件捕获工具栏 ---
                if is_first_load
                  puts "    - Sandbox Script '#{loader_name}' loaded for the first time. Capturing new toolbars..."
                  begin
                    capture_result = @toolbar_sandbox.capture_and_get_new_toolbars_data(snapshot_before, hide: true) # 仍然隐藏
                    if capture_result.is_a?(Array) && capture_result.length == 2
                      new_toolbars = capture_result[0] || []
                      snapshot_after = capture_result[1] || snapshot_before
                    else
                      puts "      - WARNING: Sandbox Toolbar capture returned unexpected data."
                    end
                  rescue => capture_error
                    puts "      - ERROR during Sandbox toolbar capture: #{capture_error.message}."
                  end
                else
                  puts "    - Sandbox Script '#{loader_name}' was already loaded. Skipping toolbar capture."
                  # snapshot_after 保持 snapshot_before
                end

              # --- 错误处理 (与 track 方法保持一致) ---
              rescue TypeError => type_error
                if type_error.message.include?("no implicit conversion of nil into Array")
                  load_error = type_error
                  puts "加载沙箱脚本 #{loader_name} 时内部出错 (TypeError: nil into Array): #{type_error.message}"
                else
                  load_error = type_error
                  puts "加载沙箱脚本 #{loader_name} 时发生意外 TypeError: #{type_error.message}"
                end
              rescue LoadError => load_err
                load_error = load_err
                puts "加载沙箱脚本 #{loader_name} 时出错 (LoadError): #{load_err.message}"
              rescue => e
                load_error = e
                puts "加载沙箱脚本 #{loader_name} 时发生未知错误: #{e.message}"
              end # End begin..rescue for load & capture

              # --- 更新下一次循环的 snapshot_before ---
              snapshot_before = snapshot_after # 这一步很关键

              # --- Block 3: 处理元数据 (先检查加载错误) ---
              if load_error
                 # 如果加载出错，记录下来但允许继续处理下一个脚本
                 puts "  -> Skipping metadata for failed script: #{loader_name}"
                 next # 跳到下一个脚本
              end

              # --- 如果加载成功，继续处理元数据 ---
              # (关联文件夹逻辑 - 适应沙箱路径)
              associated_folder = nil
              if new_extension && new_extension.respond_to?(:instance_variable_get)
                core_path = new_extension.instance_variable_get(:@path)
                if core_path && !core_path.empty?
                  require 'pathname'
                  folder_part = nil
                  if Pathname.new(core_path).absolute?
                    if core_path.start_with?(box_path) # 检查是否在当前沙箱内
                      relative_path = core_path[box_path.length..-1].gsub(/^[\\\/]/, '')
                      folder_part = relative_path.split(/[\\\/]/).first
                    end
                  else
                    folder_part = core_path.split(/[\\\/]/).first
                  end
                  if folder_part
                    potential_folder_path = File.join(box_path, folder_part)
                    if Dir.exist?(potential_folder_path)
                       associated_folder = folder_part # 直接用相对名
                    end
                  end
                end
              end
              if associated_folder.nil?
                 basename_no_ext = File.basename(loader_name, '.*')
                 potential_folder_path = File.join(box_path, basename_no_ext)
                 associated_folder = basename_no_ext if Dir.exist?(potential_folder_path)
              end

              # (准备旧数据 - 逻辑不变)
              old_metadata_for_script = migrated_metadata[loader_name]
              unless old_metadata_for_script
                # 模糊查找：如果精确匹配失败，尝试不区分大小写查找
                found_key = migrated_metadata.keys.find { |k| k.downcase == loader_name.downcase }
                old_metadata_for_script = migrated_metadata[found_key] || {}
              end

              # 兼容性读取：同时尝试读取 :captured_toolbars 和 :toolbars
              # 这样无论 Controller 传过来的是什么键，都能读到
              old_toolbars = Array(old_metadata_for_script[:captured_toolbars] || old_metadata_for_script[:toolbars])
              old_icon = old_metadata_for_script[:icon]

              # (合并工具栏和图标 - 逻辑不变)
              final_toolbars = (old_metadata_for_script[:captured_toolbars] || []) | new_toolbars.map { |tb| tb[:name] }
              new_icon_uri = nil
              # ... (从 new_toolbars 获取图标) ...
              if !new_toolbars.empty?
                  first_toolbar = new_toolbars.first
                  if first_toolbar && first_toolbar[:icons] && !first_toolbar[:icons].empty?
                    first_icon = first_toolbar[:icons].first
                    new_icon_uri = first_icon[:icon_data_uri] if first_icon
                  end
              end
              final_icon_uri = (new_icon_uri.nil? || new_icon_uri.empty?) ? old_metadata_for_script[:icon] : new_icon_uri

              # (智能合并其他字段 - 逻辑不变)
              final_name = new_extension ? _sanitize_string(new_extension.name) : old_metadata_for_script[:name]
              final_author = new_extension ? _sanitize_string(new_extension.creator) : old_metadata_for_script[:author]
              final_version = new_extension ? _sanitize_string(new_extension.version) : old_metadata_for_script[:version]
              final_description = new_extension ? _sanitize_string(new_extension.description) : old_metadata_for_script[:description]
              final_name_is_registered = new_extension ? true : (old_metadata_for_script[:name_is_registered] || false)
              final_name ||= _sanitize_string(File.basename(loader_name, '.*')) # 备用名称

              # (构建 plugin_details - 逻辑不变)
              plugin_details = {
                loader_script_name: loader_name,
                captured_toolbars: final_toolbars,
                associated_folder: associated_folder,
                icon: final_icon_uri,
                name: final_name,
                author: final_author,
                version: final_version,
                description: final_description,
                name_is_registered: final_name_is_registered
              }
              contained_plugins << plugin_details

              # extensions_before 更新已在上面完成
              # snapshot_before 更新已在上面完成

            end # End root_loader_scripts.each
          ensure
            $LOAD_PATH.delete(box_path) # 清理路径
          end # End begin..ensure for LOAD_PATH

          # --- 步骤 3: 保存插件信息到数据库 (逻辑基本不变，使用合并后的数据) ---
          old_display_info = options[:old_display_info] || {}
          new_display_info = {
            type: 'managed',
            name: options[:name],
            description_short: options[:description_short],
            source: 'local',
            root_items: root_items,
            contained_plugins: contained_plugins # 使用处理过的 contained_plugins
          }
          final_display_info = old_display_info.merge(new_display_info) do |key, old_val, new_val|
            new_val.nil? ? old_val : new_val
          end
          plugin_data_for_db = {
            id: existing_plugin_id || SecureRandom.uuid,
            rbz_name: original_filename || File.basename(rbz_path),
            display_info: final_display_info
          }
          success = @config_manager.add_or_update_sandbox_plugin_record(box_id, plugin_data_for_db)

          return [success, (success ? "安装成功" : "数据库保存失败"), plugin_data_for_db[:display_info]]

        rescue => e # 捕获解压或文件操作等更外层的错误
          cleanup_installed_files(box_path, root_items) if root_items
          return [false, "安装失败: #{e.message}\n#{e.backtrace.first(3).join("\n")}", nil] # 返回更详细的错误
        end
      end
      # 完整方法结束
                  
      # 辅助方法：检查 .rbz 包内容与目标目录的文件冲突 (V2 - 智能更新版)
      def check_for_conflicts(rbz_path, destination_root, config_manager)
        conflicts = []
        return conflicts unless Dir.exist?(destination_root)

        # 1. 获取 RBZ 包内所有根目录加载器脚本
        incoming_loaders = []
        begin
          InkZip::File.open(rbz_path) do |zip_file|
            zip_file.each do |entry|
              is_root_loader = !entry.name.include?('/') && entry.name.end_with?('.rb', '.rbs', '.rbe')
              incoming_loaders << entry.name if is_root_loader
            end
          end
        rescue
          return conflicts # RBZ包本身有问题，直接返回
        end
        return conflicts if incoming_loaders.empty?

        # 2. 获取 Plugins 目录中所有脚本，用于比对
        existing_scripts = Dir.glob(File.join(destination_root, "*.{rb,rbs,rbe,rb!,rbs!,rbe!}"))
        
        # 3. 进行模糊匹配
        incoming_loaders.each do |incoming_name|
          incoming_basename = File.basename(incoming_name, '.*')
          
          existing_scripts.each do |existing_path|
            existing_basename = File.basename(existing_path, '.*').chomp('!')
            
            if incoming_basename.casecmp(existing_basename) == 0
              # 找到了冲突，记录详细信息
              conflicts << {
                incoming_script: incoming_name,
                existing_path: existing_path,
                plugin_name: _get_plugin_name(existing_path, config_manager)
              }
              break # 找到一个匹配就不再为此 incoming_name 继续查找
            end
          end
        end
        conflicts
      end

      private

      def _sanitize_string(str)
        return "" if str.nil?
        # 强制将字符串转换为UTF-8，并替换任何无效或未定义的字符为空字符串
        str.to_s.encode('UTF-8', invalid: :replace, undef: :replace, replace: '')
      end

      # 新增辅助方法：根据脚本路径获取其“插件真名”
      def _get_plugin_name(script_path, config_manager)
        basename = File.basename(script_path)
        
        if script_path.end_with?('!')
          # 如果是禁用的，从缓存里找
          cache = config_manager.load_cached_plugins_info
          info = cache[basename.chomp('!').to_sym]
          return info[:name] if info && info[:name]
        else
          # 如果是启用的，从 Sketchup.extensions 里找
          ext = Sketchup.extensions.find { |e| File.basename(e.instance_variable_get(:@extension_path) || "") == basename }
          return ext.name if ext
        end
        
        # 如果都找不到，就返回处理过的文件名作为备用
        return File.basename(basename, '.*').chomp('!')
      end

      def extract_rbz_and_get_root_items(rbz_path, box_path)
        root_items = Set.new
        InkZip::File.open(rbz_path) do |zip_file|
          zip_file.each do |entry|
            f_path = File.join(box_path, entry.name)
            root_items.add(entry.name.split('/').first)
            
            begin
              FileUtils.mkdir_p(File.dirname(f_path))
              entry.extract(f_path) { true } # 允许覆盖
            rescue Errno::EACCES # <-- 同样捕获权限错误
              puts "权限不足，跳过已锁定的文件: #{f_path}"
              next
            end
          end
        end
        root_items.to_a
      end

      def cleanup_installed_files(box_path, items)
        return unless items.is_a?(Array)
        items.each do |item|
          full_path = File.join(box_path, item)
          FileUtils.rm_rf(full_path) if File.exist?(full_path) || Dir.exist?(full_path)
        end
      end
      
    end
  end
end
