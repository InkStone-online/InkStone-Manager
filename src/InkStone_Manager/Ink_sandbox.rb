module InkStone
  module PluginsManager
    # ==============================================================================
    # ** 工具条沙箱 (ToolbarSandbox) - 最终版 **
    #
    # 职责:
    # - 核心逻辑已替换为用户提供的、经过验证的稳定版本。
    # - 负责精确地捕获UI::Command对象并返回结构化数据。
    # ==============================================================================
    module ToolbarSandbox
      extend self

      # 1. 核心捕获逻辑：使用特殊分隔符 :::|:::
      def capture_current_commands
        cache = {}
        excluded_names = Set.new(['青砚集'])

        _get_all_toolbar_instances.each do |toolbar|
          sanitized_toolbar_name = _sanitize_string(toolbar.name)
          next if sanitized_toolbar_name.empty? || excluded_names.include?(sanitized_toolbar_name)
          
          toolbar.each_with_index do |command, index|
            next unless command.is_a?(UI::Command)
            
            sanitized_tooltip = _sanitize_string(command.tooltip).strip
            sanitized_menu = _sanitize_string(command.menu_text).strip
            
            # 智能判定：优先 tooltip -> 其次 menu_text -> 兜底 ==Unnamed==
            id_name = !sanitized_tooltip.empty? ? sanitized_tooltip : (!sanitized_menu.empty? ? sanitized_menu : "==Unnamed==")
            
            unique_id = "#{sanitized_toolbar_name}:::|:::#{index}:::|:::#{id_name}"
            
            cache[unique_id] = { 
              unique_id: unique_id,
              command: command, 
              toolbar_name: sanitized_toolbar_name
            }
          end
        end
        cache
      end

      # 增加一个 hide 关键字参数，默认为 true
      def capture_and_get_new_toolbars_data(snapshot_before, hide: true)
        snapshot_after = capture_current_commands
        new_command_ids = snapshot_after.keys - snapshot_before.keys

        return [[], snapshot_after] if new_command_ids.empty?

        new_toolbars = {}
        new_command_ids.each do |id|
          command_data = snapshot_after[id]
          command_object = command_data[:command]
          toolbar_name = command_data[:toolbar_name]
          cmd_index = command_data[:index]
          
          new_toolbars[toolbar_name] ||= { name: toolbar_name, icons: [] }
          
          # 智能判定前端显示文本
          sanitized_tooltip = _sanitize_string(command_object.tooltip).strip
          sanitized_menu = _sanitize_string(command_object.menu_text).strip
          display_tooltip = !sanitized_tooltip.empty? ? sanitized_tooltip : (!sanitized_menu.empty? ? sanitized_menu : "无法获取名称")

          new_toolbars[toolbar_name][:icons] << {
            unique_id: id,
            tooltip: display_tooltip.force_encoding("UTF-8"),
            icon_data_uri: get_icon_data_uri(command_object)
          }
        end
        
        # 只有在 hide 参数为 true 时，才执行隐藏操作
        new_toolbars.keys.each { |name| hide_original_toolbar(name) } if hide

        [new_toolbars.values, snapshot_after]
      end

      def get_icon_data_uri(command)
        icon_path = command.large_icon.empty? ? command.small_icon : command.large_icon
        return nil if icon_path.nil? || icon_path.empty? || !File.exist?(icon_path)
        
        begin
          ext = File.extname(icon_path).downcase
      
          if ext == ".pdf" && RUBY_PLATFORM =~ /darwin/i
            # --- 针对 macOS PDF 的持久化缓存处理逻辑 ---
            
            # 因为加载顺序已修正，现在可以安全地创建实例
            config_manager = ConfigManager.new
            cache_dir = config_manager.icon_cache_path
      
            hashed_name = Digest::SHA1.hexdigest(icon_path) + ".png"
            cached_png_path = File.join(cache_dir, hashed_name)
      
            if File.exist?(cached_png_path)
              # 缓存命中：直接读取
              image_data = File.binread(cached_png_path)
            else
              # 缓存未命中：执行转换
              sips_command = "sips -s format png -Z 128 \"#{icon_path}\" --out \"#{cached_png_path}\""              
              # 检查命令是否成功执行
              if system(sips_command, out: File::NULL, err: File::NULL) && File.exist?(cached_png_path)
                image_data = File.binread(cached_png_path)
              else
                # 转换失败时，打印日志并返回 nil
                puts "InkStone Warning: Failed to convert PDF icon: #{icon_path}"
                return nil
              end
            end
            
            # 统一进行 Base64 编码和返回
            base64_string = Base64.strict_encode64(image_data)
            return "data:image/png;base64,#{base64_string}"
            
          else
            # --- 处理 SVG, PNG 等格式的原始逻辑 ---
            image_data = File.binread(icon_path)
            base64_string = Base64.strict_encode64(image_data)
            mime_type = case ext
                        when ".svg" then "image/svg+xml"
                        when ".png" then "image/png"
                        when ".jpg", ".jpeg" then "image/jpeg"
                        # 对于无法显示的PDF（在Windows上或转换失败时），返回流类型
                        # 这样前端可以知道有图标但无法显示，而不是直接忽略
                        else "application/octet-stream"
                        end
            return "data:#{mime_type};base64,#{base64_string}"
          end
        rescue => e
          # 增加详细的错误日志，这对于调试至关重要
          puts "InkStone Error in get_icon_data_uri for path '#{icon_path}': #{e.message}"
          puts e.backtrace.first(5).join("\n")
          return nil # 发生任何未预料的异常时，返回 nil
        end
      end
      
      def get_all_toolbars_with_icons
        toolbars_map = {}
        
        begin
          # 这是当前唯一受官方支持的、用于发现所有已实例化工具栏的方法。
          # 我们将依赖此方法来构建完整的列表。
          _get_all_toolbar_instances.each do |toolbar|
            # 忽略没有名称的工具栏，它们通常是内部使用或有问题的。
            next if toolbar.name.nil? || toolbar.name.empty?
            
            # 我们只关心那些实际包含命令和图标的工具栏。
            # get_last_state == 0 表示工具栏可见, 1 表示隐藏, 2 表示从未显示过。
            # 只要工具栏对象存在，无论状态如何，我们都应该获取它。
            next if toolbar.count == 0
      
            icons_data = []
            toolbar.each do |command|
              next unless command.is_a?(UI::Command)
              
              # 调用我们之前修复过的、带有PDF转换和缓存功能的图标获取方法。
              icon_uri = get_icon_data_uri(command)
              
              # 只要能成功获取图标，就将其加入列表。
              icons_data << { icon_data_uri: icon_uri } if icon_uri
            end
            
            # 即使工具栏有命令，也可能因为图标都是PDF且转换失败而导致icons_data为空。
            # 但我们仍然需要列出这个工具栏，所以即使没有图标也添加。
            # 这样可以确保列表的完整性，没有图标的前端可以显示一个默认占位符。
            # 更新：根据用户需求，只显示有图标的工具栏可能更清晰。
            # 如果需要显示所有，可以移除 `unless icons_data.empty?` 这个判断。
            unless icons_data.empty?
              if toolbars_map.key?(toolbar.name)
                # 合并可能存在的同名工具栏的图标
                toolbars_map[toolbar.name][:icons].concat(icons_data)
                toolbars_map[toolbar.name][:icons].uniq!
              else
                toolbars_map[toolbar.name] = { name: toolbar.name, icons: icons_data }
              end
            end
          end
        rescue => e
          # 增加一个错误提示，便于调试
          puts "在扫描工具栏时发生错误: #{e.message}"
          puts e.backtrace
        end
      
        # 移除了对已不存在的 `Sketchup.toolbar_names` 的调用。
        # 最终返回一个按名称排序的工具栏列表。
        all_toolbars_data = toolbars_map.values
        all_toolbars_data.sort_by! { |tb| tb[:name] }
        
        return all_toolbars_data
      end

      # 2. 补全：同步修改 capture_existing_toolbars_by_name (确保 ID 一致)
      def capture_existing_toolbars_by_name(names_list, existing_command_cache)
        return [[], existing_command_cache] if names_list.nil? || names_list.empty?
        found_toolbars = {}
        updated_command_cache = existing_command_cache.dup

        _get_all_toolbar_instances.each do |toolbar|
          sanitized_toolbar_name = _sanitize_string(toolbar.name)
          if names_list.include?(sanitized_toolbar_name)
            unique_commands = toolbar.select { |item| item.is_a?(UI::Command) }.uniq do |cmd|
              [_sanitize_string(cmd.menu_text), _sanitize_string(cmd.tooltip), _sanitize_string(cmd.status_bar_text)]
            end

            icons_for_this_toolbar = []
            unique_commands.each_with_index do |command, index|
              sanitized_tooltip = _sanitize_string(command.tooltip).strip
              sanitized_menu = _sanitize_string(command.menu_text).strip
              
              id_name = !sanitized_tooltip.empty? ? sanitized_tooltip : (!sanitized_menu.empty? ? sanitized_menu : "==Unnamed==")
              display_tooltip = !sanitized_tooltip.empty? ? sanitized_tooltip : (!sanitized_menu.empty? ? sanitized_menu : "无法获取名称")
              
              unique_id = "#{sanitized_toolbar_name}:::|:::#{index}:::|:::#{id_name}"

              updated_command_cache[unique_id] ||= {
                unique_id: unique_id,
                command: command,
                toolbar_name: sanitized_toolbar_name
              }
              icons_for_this_toolbar << {
                unique_id: unique_id,
                tooltip: display_tooltip.force_encoding("UTF-8"),
                icon_data_uri: get_icon_data_uri(command)
              }
            end
            found_toolbars[sanitized_toolbar_name] = { name: sanitized_toolbar_name, icons: icons_for_this_toolbar }
          end
        end
        [found_toolbars.values, updated_command_cache]
      end

      def get_all_toolbar_names
        _get_all_toolbar_instances.map(&:name).compact.reject(&:empty?).uniq.sort
      end

      # --- 新增方法：直接从内存获取指定名称工具栏的数据 ---
      def get_toolbar_data(toolbar_name)
        sanitized_target = _sanitize_string(toolbar_name)
        
        _get_all_toolbar_instances.each do |toolbar|
          # 匹配净化后的工具栏名称
          if _sanitize_string(toolbar.name) == sanitized_target
            next if toolbar.count == 0
            
            icons_data = []
            toolbar.each_with_index do |command, index|
              next unless command.is_a?(UI::Command)
              
              sanitized_tooltip = _sanitize_string(command.tooltip).strip
              sanitized_menu = _sanitize_string(command.menu_text).strip
              
              id_name = !sanitized_tooltip.empty? ? sanitized_tooltip : (!sanitized_menu.empty? ? sanitized_menu : "==Unnamed==")
              display_tooltip = !sanitized_tooltip.empty? ? sanitized_tooltip : (!sanitized_menu.empty? ? sanitized_menu : "无法获取名称")
              
              # 统一使用 :::|:::
              unique_id = "#{sanitized_target}:::|:::#{index}:::|:::#{id_name}"
              
              icons_data << {
                unique_id: unique_id,
                tooltip: display_tooltip.force_encoding("UTF-8"),
                icon_data_uri: get_icon_data_uri(command)
              }
            end
            
            # 返回标准的工具栏数据结构
            return { 
              name: sanitized_target, 
              icons: icons_data,
              is_live: true # 内存中的必然是 live 状态
            }
          end
        end
        nil # 如果内存中没找到则返回 nil
      end

      private

      # 新增方法：统一聚合 ObjectSpace 和 Catcher 拦截器中的工具栏实例
      def _get_all_toolbar_instances
        instances = []
        # 1. 获取仍然存活在内存中的常规对象
        ObjectSpace.each_object(UI::Toolbar) { |t| instances << t }
        
        # 2. 获取被我们的前置拦截器“强引用”续命的对象
        if defined?(::InkStone::ToolbarCatcher)
          instances.concat(::InkStone::ToolbarCatcher.captured_toolbars.values)
        end
        
        # 3. 去重并返回
        instances.uniq
      end

      def hide_original_toolbar(toolbar_name)
        _get_all_toolbar_instances.each do |toolbar|
          if toolbar.name == toolbar_name
            toolbar.hide if toolbar.get_last_state != 2 # 仅在非隐藏状态时隐藏
            return
          end
        end
      end

      def _sanitize_string(str)
        return "" if str.nil?
        str.to_s.encode('UTF-8', invalid: :replace, undef: :replace, replace: '')
      end

    end
  end
end
