
module InkStone
  module PluginsManager

    module MenuTracker
      class << self
        # 直接桥接到前置 Catcher 的数据和开关上
        def menu_tree
          defined?(::InkStone::UICatcher) ? ::InkStone::UICatcher.menu_tree : []
        end
        
        def is_active=(state)
          ::InkStone::UICatcher.is_active = state if defined?(::InkStone::UICatcher)
        end
        
        def is_active
          defined?(::InkStone::UICatcher) ? ::InkStone::UICatcher.is_active : false
        end

        def init_hooks
          # 这里留空即可，因为前置程序已经在 SketchUp 启动的第 0 秒完成挂载了。
          # 留着这个空方法只是为了兼容你之前代码里写的 init_hooks 调用不报错。
        end
      end
    end

    # --- 辅助类：伪造的命令对象 (用于兼容 execute_captured_command) ---
    class MockInkCommand
      attr_reader :proc, :tooltip, :menu_text, :status_bar_text
      def initialize(proc_block, name)
        @proc = proc_block
        @tooltip = name
        @menu_text = name
        @status_bar_text = name
      end
    end

    # ==============================================================================
    # ** 主控制器 (Controller) - V11 最终稳定版 **
    # 结合了增量捕获和增量式会话缓存，解决了所有已知问题
    # ==============================================================================
    class Controller
      #定义受保护的插件列表和对应的提示信息
      # 升级后的结构：支持工具栏定义和自定义类型显示
      PROTECTED_PLUGINS = {
        'su_sandbox.rb' => { 
          msg: '是系统核心插件，不支持此操作。', 
          toolbars: ['Sandbox Tools', '沙箱'], # 包含英文和可能的中文名
          type_label: '系统插件'
        },
        'su_assistant.rb' => { 
          msg: '是系统核心插件，不支持此操作。', 
          toolbars: ['AI Assistant'], 
          type_label: '系统插件'
        },
        'su_diffusion.rb' => { 
          msg: '是系统核心插件，不支持此操作。', 
          toolbars: ['AI Render'], 
          type_label: '系统插件'
        },
        'su_dynamiccomponents.rb' => { 
          msg: '是系统核心插件，不支持此操作。', 
          toolbars: ['Dynamic Components', '动态组件'],
          type_label: '系统插件'
        },
        'su_trimble_connect.rb' => { 
          msg: '是系统核心插件，不支持此操作。', 
          toolbars: ['Trimble Connect'],
          type_label: '系统插件'
        },
        'su_pcp.rb' => { 
          msg: '是系统核心插件，不支持此操作。', 
          toolbars: ['Trimble Scan Essentials'], 
          type_label: '系统插件'
        },
        'su_extension_migrator.rb' => { 
          msg: '是系统核心插件，不支持此操作。', 
          toolbars: [],
          type_label: '系统插件'
        },
        'su_revit_importer_installer.rb' => { 
          msg: '是系统核心插件，不支持此操作。', 
          toolbars: ['Revit Importer', 'Revit 导入器'],
          type_label: '系统插件'
        },
        'habitat_site_context.rb' => { 
          msg: '是系统核心插件，不支持此操作。', 
          toolbars: ['Add Location', '添加位置'],
          type_label: '系统插件'
        },
        'habitat_analysis_hub.rb' => { 
          msg: '是系统核心插件，不支持此操作。', 
          toolbars: ['Analysis Hub', '分析中心'],
          type_label: '系统插件'
        },
        '!_ink_start_helper.rb' => { 
          msg: '是核心插件，不支持此操作。', 
          toolbars: [],
          type_label: '系统插件'
        },
        'InkStone_Manager.rb' => { 
          msg: '自身不支持此操作。', 
          toolbars: ['Ink 青砚集'],
          type_label: '青砚集' # 特殊标注
        }
      }.freeze

      LONG_LOAD_PLUGINS = Set.new([
        'zMekpooPlugin.rb',
        'zzzzzSuMore.rb',
        'YUN.rb',
        'SHU.rb',
        '!!!Sketchmax_RCM_SU.rb'
        # 你可以在这里继续添加已知的加载特别慢的插件
      ]).freeze

      def initialize
        @config_manager = nil # 改为占位
        @dialog_manager = DialogManager.new(self)
        @toolbar_sandbox = ToolbarSandbox
        @packer = Packer.new(nil, @toolbar_sandbox)
        @captured_command_cache = {}
        @session_toolbars_cache = {}
        @loaded_scripts = Set.new
        @icon_picker_dialog = nil
        @current_box_id_for_icon = nil
        @uninstaller_dialog = nil
        @add_system_toolbar_dialog = nil
        @settings_dialog = nil
        @import_context = {}
        @is_install_notification_pending = false
        @is_installing_with_deps = false
        @last_known_active_tab_id = 'default' 
        @temporary_plugin_data_cache = {}
        @original_dialog_height = nil
        UI.start_timer(0.1, false) do
          # 仅在此处实例化一次
          @config_manager = ConfigManager.new
          @packer.instance_variable_set(:@config_manager, @config_manager)
          @config_manager.ensure_base_directories_exist
          
          # 启动时自动去重：禁用态插件若同时存在 .rb 与 .rb!，删除旧 .rb! 并将新 .rb 重命名为 .rb!
          _reconcile_duplicate_disabled_loaders
          
          # 启动雷达扫描
          start_detection_radar 
          
          # 首次安装引导
          if @config_manager.is_fresh_install
            UI.start_timer(1.5, false) { prompt_initial_bulk_detection }
          end
          
          @active_watchdogs = Set.new
        end
      end

      # 解决 NameError 的刷新方法
      def self.refresh_unified_view
        # 使用绝对路径引用 Dialog 模块
        if defined?(::InkStone::PluginsManager::Dialog)
          ::InkStone::PluginsManager::Dialog.execute_js("app.refreshUnifiedViewIfActive()")
        else
          puts "InkStone Warning: 找不到 Dialog 模块，无法刷新 UI"
        end
      end

      # 解析工具栏图标
      def self.parse_toolbar_rich_info(toolbar_objs)
        toolbar_objs.map do |tb|
          icons = []
          tb.each do |item|
            if item.is_a?(UI::Command)
              path = item.large_icon || item.small_icon
              icons << path if path && !path.empty?
            end
          end
          { "name" => tb.name, "icons" => icons.uniq.first(4) }
        end
      end

      # 新增一个辅助方法来安全获取 config_manager
      def ensure_config_loaded!
        @config_manager ||= ConfigManager.new
      end

      def reset_all_windows
        # 调用我们新集成的方法
        InkStone::WindowResetter.reset_dialog_positions
      end

      def set_active_tab_id(tab_id)
        @last_known_active_tab_id = tab_id if tab_id && !tab_id.empty?
      end

      def on_uninstaller_dialog_close
        # 当对话框关闭时，彻底销毁其实例引用，确保下次调用时创建干净的新对象
        @uninstaller_dialog = nil
      end

      def show_main_dialog
        @dialog_manager.toggle
      end

      def on_dialog_ready
        request_initial_data
        start_highlight_sync_timer if defined?(::InkToolbar)
      end

      # 在发送初始数据时，总是附加上当前的用户信息。
      def request_initial_data
        @config_manager.reconcile_boxes_on_startup!
        data = @config_manager.get_display_data # 获取 tabs, boxes, settings

        # --- 新增：计算并添加 min_width ---
        # 1. 从获取到的 data 中提取 settings
        settings = data[:settings] || {} # 使用已加载的设置，如果不存在则用空哈希

        # 2. 复制 DialogManager 中计算 min_width 的逻辑
        scale_str = settings[:uiScale] || '100%'
        scale_factor = scale_str.to_s.gsub('%', '').to_f / 100.0
        su_version_major = Sketchup.version.to_i
        # (保持与 dialog_options 一致的基础值)
        base_min_width = su_version_major >= 24 ? 221 : 237
        calculated_min_width = (base_min_width * scale_factor).to_i

        # 3. 将计算结果添加到要发送给前端的数据包中
        data[:min_width] = calculated_min_width

        platform_info = {
          platform: RUBY_PLATFORM =~ /mswin|mingw/ ? 'windows' : 'macos'
        }
        data.merge!(platform_info)

        # 发送包含 min_width 的完整数据给前端
        @dialog_manager.call_js('app.loadInitialData', data)
      end

      def request_box_content(box_id, force_recapture = false, expand_after_load = false)
        # ----------------------------------------------------------------------
        # 1. 缓存检查
        # ----------------------------------------------------------------------
        @session_toolbars_cache.delete(box_id) if force_recapture
        
        cached_data = @session_toolbars_cache[box_id]
        if cached_data && !cached_data.empty?
          box_manifest = @config_manager.load_box_manifest(box_id)
          latest_order = box_manifest[:toolbar_order] || []
          resorted_data = cached_data.sort_by do |tb|
            latest_order.index(tb[:name]) || Float::INFINITY
          end
          @session_toolbars_cache[box_id] = resorted_data
          @dialog_manager.call_js('app.displayBoxContent', box_id, resorted_data, expand_after_load)
          return
        end
          
        box_manifest = @config_manager.load_box_manifest(box_id)
        box_type = box_manifest[:type] || 'sandbox'
  
        # ==================================================================
        # --- 逻辑分支 A: 如果是“插件集 (Collection)” ---
        # ==================================================================
        if box_type == 'collection'
          UI.start_timer(0.1, false) do
            all_toolbars_for_session = []
            all_toolbar_names_for_order = Set.new
            
            # ==============================================================
            # [Part 1] 快捷方式处理 (Shortcuts) - 纯数据提取，不再物理加载！
            # ==============================================================
            shortcuts_to_load = (box_manifest[:plugins] || []).select { |sc| sc[:target_path] }
            
            # 加载全局缓存，以备不时之需
            plugin_cache = @config_manager.load_cached_plugins_info
            
            shortcuts_to_load.each do |shortcut|
               loader_script_name = shortcut.dig(:display_info, :loader_script_name)
               next unless loader_script_name
               
               target_toolbars = shortcut.dig(:display_info, :toolbars) || []
               next if target_toolbars.empty?
               
               # 1. 判断该插件是否已经在内存中运行
               is_live = _is_plugin_loaded_in_memory?(loader_script_name)
               
               # 2. 如果在运行，优先获取实时数据 (防止内存状态与数据库脱节)
               if is_live
                 target_toolbars.each do |tb_name|
                    live_data = @toolbar_sandbox.get_toolbar_data(tb_name)
                    if live_data
                       all_toolbars_for_session << live_data
                       all_toolbar_names_for_order.add(tb_name)
                       _register_commands_map(live_data, loader_script_name)
                    end
                 end
               else
                 # 3. 如果没在运行，直接从数据库(plugin_cache)提取 toolbars_atomic
                 cached_plugin_data = plugin_cache[loader_script_name.to_sym]
                 
                 if cached_plugin_data && cached_plugin_data[:toolbars_atomic]
                    target_toolbars.each do |tb_name|
                       # 优先级 A: 原子快照命中
                       atomic_tb = cached_plugin_data[:toolbars_atomic].find { |t| t[:name] == tb_name || t["name"] == tb_name }
                       if atomic_tb
                          icons_list = atomic_tb[:icons] || atomic_tb["icons"] || []
                          formatted_tb = {
                            name: atomic_tb[:name] || atomic_tb["name"],
                            icons: icons_list.map { |i| 
                              { 
                                unique_id: i[:unique_id] || i["unique_id"], 
                                tooltip: i[:tooltip] || i["tooltip"], 
                                icon_data_uri: i[:icon_data_uri] || i["icon_data_uri"] 
                              } 
                            },
                            is_live: false
                          }
                          all_toolbars_for_session << formatted_tb
                          all_toolbar_names_for_order.add(tb_name)
                          _register_commands_map(formatted_tb, loader_script_name)
                       else
                          # 优先级 B: 尝试去 toolbars_cache 读旧的 json 缓存
                          disk_data = @config_manager.read_toolbar_cache(loader_script_name, tb_name)
                          if disk_data
                             disk_data[:is_live] = false
                             all_toolbars_for_session << disk_data
                             all_toolbar_names_for_order.add(tb_name)
                             _register_commands_map(disk_data, loader_script_name)
                             
                          # 优先级 C: JSON 缓存丢失，使用 previews 拼凑假 ID 兜底
                          elsif cached_plugin_data[:toolbar_previews]
                             icons_uris = cached_plugin_data[:toolbar_previews][tb_name] || cached_plugin_data[:toolbar_previews][tb_name.to_sym] || []
                             unless icons_uris.empty?
                                puts "青砚集 Warning: [Part1] 仅 previews 兜底命中 -> '#{tb_name}'"
                                formatted_tb = {
                                  name: tb_name,
                                  icons: icons_uris.map.with_index { |uri, idx| 
                                    { 
                                      unique_id: "#{tb_name}:::|:::#{idx}:::|:::==Unnamed==", 
                                      tooltip: "需重新检测信息", 
                                      icon_data_uri: uri 
                                    } 
                                  },
                                  is_live: false
                                }
                                all_toolbars_for_session << formatted_tb
                                all_toolbar_names_for_order.add(tb_name)
                             end
                          end
                       end
                    end
                 else
                    puts "青砚集 Warning: 插件 '#{loader_script_name}' 未找到工具栏快照数据。"
                 end
               end
            end
  
            # ==============================================================
            # [Part 2] 托管工具栏处理 (Managed Toolbars) - 懒加载 + 自动启用逻辑
            # ==============================================================
            
            target_toolbar_names = box_manifest[:toolbar_order] || []
            loaded_shortcut_names = all_toolbars_for_session.map { |tb| tb[:name] }
            remaining_names = target_toolbar_names - loaded_shortcut_names
            
            remaining_names.each do |tb_name|
              is_ink_managed = defined?(::InkToolbar::API) && ::InkToolbar::API.get_all_workflows.any? { |w| (w[:name] || w['name']) == tb_name }

              toolbar_data = nil
              plugin_file = nil

              if is_ink_managed
                ink_results = _fetch_specific_ink_toolbars([tb_name])
                toolbar_data = ink_results.first
                if toolbar_data
                  toolbar_data[:is_live] = true
                  plugin_file = "InkToolbar"
                end
              else
                plugin_file = @config_manager.find_plugin_by_toolbar_name(tb_name)
                if plugin_file
                  is_loaded = _is_plugin_loaded_in_memory?(plugin_file)

                  if is_loaded
                    toolbar_data = @toolbar_sandbox.get_toolbar_data(tb_name)
                  else
                    # 优先级 A: 原子快照读取
                    cache = @config_manager.load_cached_plugins_info
                    cached_data = cache[plugin_file.to_sym]
                    
                    if cached_data && cached_data[:toolbars_atomic]
                      atomic_tb = cached_data[:toolbars_atomic].find { |t| t[:name] == tb_name || t["name"] == tb_name }
                      if atomic_tb
                        icons_list = atomic_tb[:icons] || atomic_tb["icons"] || []
                        toolbar_data = {
                          name: atomic_tb[:name] || atomic_tb["name"],
                          icons: icons_list.map { |i| 
                            { 
                              unique_id: i[:unique_id] || i["unique_id"], 
                              tooltip: i[:tooltip] || i["tooltip"], 
                              icon_data_uri: i[:icon_data_uri] || i["icon_data_uri"] 
                              } 
                            },
                            is_live: false
                          }
                        end
                      end
                      
                      # 优先级 B: 如果原子快照未命中，读取旧版 JSON 缓存
                      if toolbar_data.nil?
                        disk_data = @config_manager.read_toolbar_cache(plugin_file, tb_name)
                        if disk_data
                          toolbar_data = disk_data
                          toolbar_data[:is_live] = false
                          
                        # 优先级 C: JSON 也丢失，使用 previews 拼凑假 ID 兜底
                        elsif cached_data && cached_data[:toolbar_previews]
                          icons_uris = cached_data[:toolbar_previews][tb_name] || cached_data[:toolbar_previews][tb_name.to_sym] || []
                          unless icons_uris.empty?
                            puts "青砚集 Warning: [Part2] 仅 previews 兜底命中 -> '#{tb_name}'"
                            toolbar_data = {
                              name: tb_name,
                              icons: icons_uris.map.with_index { |uri, idx| 
                                { 
                                  unique_id: "#{tb_name}:::|:::#{idx}:::|:::==Unnamed==", 
                                  tooltip: "需重新检测信息", 
                                  icon_data_uri: uri 
                                } 
                              },
                              is_live: false
                            }
                          end
                        end
                      end
                      
                      # 兜底：如果连 previews 都没有，走强制救援加载
                      if toolbar_data.nil?
                        full_path = _resolve_plugin_path(plugin_file)
                        if full_path
                          new_tbs = _load_and_capture_all(full_path, box_id)
                          toolbar_data = new_tbs.find { |tb| tb[:name] == tb_name }
                        end
                      end
                    end
                  else
                    # 原生工具栏
                    captured_list, _ = @toolbar_sandbox.capture_existing_toolbars_by_name([tb_name], @captured_command_cache)
                    toolbar_data = captured_list.first
                  end
                  toolbar_data[:is_live] = true if toolbar_data && toolbar_data[:is_live].nil?
              end
              
              if toolbar_data
                all_toolbars_for_session << toolbar_data
                all_toolbar_names_for_order.add(toolbar_data[:name])
                _register_commands_map(toolbar_data, plugin_file || "Unknown")
              end
            end
  
            # ==============================================================
            # [Part 3] 排序与去重 (Display)
            # ==============================================================
            final_order = (box_manifest[:toolbar_order] || []) | all_toolbar_names_for_order.to_a
  
            sorted_toolbars = all_toolbars_for_session.sort_by do |tb|
              final_order.index(tb[:name]) || Float::INFINITY
            end
  
            final_deduplicated_toolbars = sorted_toolbars.uniq { |tb| tb[:name] }

            # 新增：在发给前端前，应用自定义 Tooltip 覆盖
            final_deduplicated_toolbars = _apply_custom_tooltips(final_deduplicated_toolbars)
  
            @session_toolbars_cache[box_id] = final_deduplicated_toolbars
            @dialog_manager.call_js('app.displayBoxContent', box_id, final_deduplicated_toolbars, expand_after_load)
          end
  
        # ==================================================================
        # --- 逻辑分支 B: 沙箱 (Sandbox) - 保持原有完整逻辑 ---
        # ==================================================================
        else
          box_path = @config_manager.get_box_path(box_id)
          return unless box_path && Dir.exist?(box_path)
  
          UI.start_timer(0.1, false) do
            begin
              box_manifest = @config_manager.load_box_manifest(box_id)
              return unless box_manifest
  
              all_toolbar_names_to_capture = Set.new
              (box_manifest[:plugins] || []).each do |plugin_record|
                (plugin_record.dig(:display_info, :contained_plugins) || []).each do |contained_plugin|
                  all_toolbar_names_to_capture.merge(contained_plugin[:captured_toolbars] || [])
                end
              end
              all_toolbar_names_to_capture.merge(box_manifest[:toolbar_order] || [])
  
              if all_toolbar_names_to_capture.empty?
                 @session_toolbars_cache[box_id] = []
                 @dialog_manager.call_js('app.displayBoxContent', box_id, [], expand_after_load)
                 next
              end
  
              snapshot_before = @toolbar_sandbox.capture_current_commands
  
              $LOAD_PATH.unshift(box_path) unless $LOAD_PATH.include?(box_path)
              load_plugins_for_box(box_path, box_manifest)
  
              newly_captured_toolbars_data, snapshot_after = @toolbar_sandbox.capture_and_get_new_toolbars_data(snapshot_before, hide: true)
              @captured_command_cache.merge!(snapshot_after)
  
              existing_toolbars_data, final_snapshot = @toolbar_sandbox.capture_existing_toolbars_by_name(
                all_toolbar_names_to_capture.to_a,
                snapshot_after
              )
              @captured_command_cache.merge!(final_snapshot)
  
              all_toolbars_data_for_this_box = merge_toolbar_data(newly_captured_toolbars_data.each { |tb| tb[:is_live] = true }, existing_toolbars_data.each { |tb| tb[:is_live] = true })
              final_order = (box_manifest[:toolbar_order] || []) | all_toolbars_data_for_this_box.map { |tb| tb[:name] }
  
              sorted_toolbars_for_ui = all_toolbars_data_for_this_box.sort_by do |tb|
                final_order.index(tb[:name]) || Float::INFINITY
              end

              # 新增：在发给前端前，应用自定义 Tooltip 覆盖
              sorted_toolbars_for_ui = _apply_custom_tooltips(sorted_toolbars_for_ui)
  
              @session_toolbars_cache[box_id] = sorted_toolbars_for_ui
              @dialog_manager.call_js('app.displayBoxContent', box_id, sorted_toolbars_for_ui, expand_after_load)
  
            rescue => e
              puts "[ERROR] Failed to load/capture content for sandbox #{box_id}: #{e.message}"
              @session_toolbars_cache[box_id] = []
              @dialog_manager.call_js('app.displayBoxContent', box_id, [], expand_after_load)
            ensure
              $LOAD_PATH.delete(box_path) if $LOAD_PATH.include?(box_path)
            end
          end
        end
      end

      # ----------------------------------------------------------------------
      # [新增辅助方法]
      # ----------------------------------------------------------------------
  
      # ----------------------------------------------------------------------
      # 1. 更新注册方法：记录 tooltip, menu_text 与 index 供三重救援使用
      # ----------------------------------------------------------------------
      def _register_commands_map(toolbar_data, plugin_file)
        @command_map ||= {}
        (toolbar_data[:icons] || []).each do |icon|
          @command_map[icon[:unique_id]] = {
            path: plugin_file,
            toolbar_name: toolbar_data[:name]
          }
        end
      end
  
      # --- 辅助方法：多路径文件查找 (增强版：支持禁用后缀) ---
      def _resolve_plugin_path(plugin_filename)
        # 定义搜索路径列表
        search_dirs = [
          @config_manager.plugins_path,                        # .../data/managed_plugins
          Sketchup.find_support_file('Plugins'),               # .../AppData/.../Plugins
          File.join(Sketchup.find_support_file('Plugins'), '..', 'Tools') # .../Tools
        ]
        
        # 定义可能的文件名变体 
        # 1. 原名 (如 "plugin.rb")
        # 2. 禁用名 (如 "plugin.rb!")
        candidates = [plugin_filename, "#{plugin_filename}!"]
  
        search_dirs.each do |base_dir|
          next unless base_dir && Dir.exist?(base_dir)
          
          candidates.each do |candidate|
            full_path = File.join(base_dir, candidate)
            return full_path if File.exist?(full_path)
          end
        end
        
        # 兜底：尝试不区分大小写查找 (解决 Windows 路径大小写偶发问题)
        search_dirs.each do |base_dir|
          next unless base_dir && Dir.exist?(base_dir)
          
          entries = Dir.entries(base_dir)
          candidates.each do |candidate|
            match = entries.find { |e| e.downcase == candidate.downcase }
            return File.join(base_dir, match) if match
          end
        end
        
        nil
      end

      # --- 新增：刷新 UI 中的特定工具栏 (当懒加载发现数据变更时) ---
      def _refresh_ui_for_updated_toolbar(toolbar_name, new_data)
        return unless @session_toolbars_cache && !@session_toolbars_cache.empty?

        @session_toolbars_cache.each do |box_id, toolbars_list|
          next unless toolbars_list.is_a?(Array)

          # 查找该 Box 中是否包含目标工具栏 (按名称匹配)
          target_index = toolbars_list.index { |tb| tb[:name] == toolbar_name }
          
          if target_index
            puts "  [UI Refresh] Updating toolbar '#{toolbar_name}' in box '#{box_id}' with live data..."
            
            # 1. 更新内存缓存：用最新的实时数据(new_data)替换旧的缓存数据
            toolbars_list[target_index] = new_data
            
            # 对刚从内存中拉取的新鲜数据，立即应用自定义名称覆盖
            # 注意：_apply_custom_tooltips 接收数组，这里我们将单个工具栏打包成数组传进去
            _apply_custom_tooltips([toolbars_list[target_index]])
            
            # 2. 推送更新给前端
            # 使用 displayBoxContent 局部刷新该 Box，保持当前折叠状态 (expand=false)
            @dialog_manager.call_js('app.displayBoxContent', box_id, toolbars_list, false)
          end
        end
      end
  
      # --- 修复版：针对特定工具栏的静默加载与缓存 ---
      def _load_capture_and_cache_specific(plugin_filename, target_toolbar_name)
        full_path = _resolve_plugin_path(plugin_filename)
  
        unless full_path
          puts "[LazyLoad] [Error] 找不到插件文件: #{plugin_filename}"
          return nil 
        end
  
        # --- 关键修复：不要在这里手动 rename，直接把带 ! 的原始路径传下去 ---
        new_toolbars = _load_and_capture_all(full_path)
        
        target = new_toolbars.find { |tb| tb[:name] == target_toolbar_name }
        
        if target
          puts "[LazyLoad] [Success] 成功捕获工具栏: '#{target_toolbar_name}'."
        else
          puts "[LazyLoad] [Info] 尝试从内存获取实时数据..."
          target = InkStone::PluginsManager::ToolbarSandbox.get_toolbar_data(target_toolbar_name)
        end
        
        target[:is_live] = true if target 
        target
      end
  
      # --- 修改版：始终触发 Watchdog ---
      def _load_and_capture_all(target_load_path, box_id = nil)
        return [] unless File.exist?(target_load_path)
        
        snapshot_before = @toolbar_sandbox.capture_current_commands
        loader_script_name = File.basename(target_load_path)
        clean_name = loader_script_name.chomp('!') 
        
        begin
          require_with_dependency_support(target_load_path, loader_script_name)
        rescue => e
          puts "[Rescue] [Error] 加载插件失败: #{e.message}"
        end
      
        # 1. 立即捕获一次
        new_toolbars, _ = @toolbar_sandbox.capture_and_get_new_toolbars_data(snapshot_before)
        
        # 记录立即加载到的工具栏名称，用于给 Watchdog 去重
        processed_names = []

        if !new_toolbars.empty?
          new_toolbars.each do |tb_data|
            _handle_captured_toolbar(tb_data, clean_name)
            processed_names << tb_data[:name]
          end
        end
        
        # 2. 无论上面是否有结果，都启动异步监控
        # 传入 processed_names，避免监控器重复处理
        trigger_delayed_toolbar_watchdog(clean_name, snapshot_before, box_id, 0, processed_names)
        
        new_toolbars
      end

      # 抽取公用处理逻辑（可选，为了代码简洁）
      def _handle_captured_toolbar(tb_data, clean_name)
        if tb_data[:toolbar_obj] && tb_data[:toolbar_obj].respond_to?(:hide)
          tb_data[:toolbar_obj].hide 
        end
        tb_data[:is_live] = true

        _register_commands_map(tb_data, clean_name)
      end

      # --- 修改版：增加去重逻辑的 Watchdog ---
      def trigger_delayed_toolbar_watchdog(clean_name, snapshot_before, box_id = nil, count = 0, processed_names = [])
        return if count > 6 # 3秒上限
      
        UI.start_timer(0.5, false) do
          # 再次对比快照获取所有新工具栏
          all_new_found, _ = @toolbar_sandbox.capture_and_get_new_toolbars_data(snapshot_before)
          
          # 找出那些“之前没发现，现在发现了”的工具栏
          really_new = all_new_found.select { |tb| !processed_names.include?(tb[:name]) }
          
          if !really_new.empty?
            puts "[Watchdog] 捕获到新的延迟生成项: #{really_new.map{|t| t[:name]}.join(', ')}"
            
            really_new.each do |tb_data|
              # 执行常规加载流程
              _handle_captured_toolbar(tb_data, clean_name)
              
              # 更新已处理列表，防止下一轮 Watchdog 重复进入
              processed_names << tb_data[:name]

              # UI 刷新逻辑
              if box_id
                request_box_content(box_id, true, false) 
              else
                _refresh_ui_for_updated_toolbar(tb_data[:name], tb_data)
              end
            end
          end

          # 继续下一轮监控（直到次数耗尽），以防插件有多次延迟创建行为
          trigger_delayed_toolbar_watchdog(clean_name, snapshot_before, box_id, count + 1, processed_names)
        end
      end

      # ----------------------------------------------------------------------
      # 2. 更新执行方法：增加“救援模式” (ID自解析与三重匹配版)
      # ----------------------------------------------------------------------
      def execute_command(unique_id)
        puts "[Execute] User clicked ID: #{unique_id}"
  
        # --- 阶段 1: 内存直达 (最快) ---
        cmd = InkStone::PluginsManager::ToolbarSandbox.get_command_by_id(unique_id)
        if cmd
          puts "  -> [Hit Memory] Executing directly."
          cmd.proc.call
          return
        end
  
        # --- 阶段 2: 懒加载 (Lazy Load) ---
        info = @command_map[unique_id]
        unless info
          UI.messagebox("错误：无法找到该图标的关联信息 (Unknown ID)。请尝试刷新工具集。")
          return
        end
  
        plugin_filename = info[:path]
        toolbar_name = info[:toolbar_name]

        # 核心解析：直接从 unique_id 中逆向提取名称与序号
        saved_name = "==Unnamed=="
        saved_index = 0
        if unique_id.include?(":::|:::")
          parts = unique_id.split(':::|:::')
          saved_name = parts[-1].to_s.force_encoding("UTF-8")
          saved_index = parts[-2].to_i
        elsif unique_id.include?(":::")
          parts = unique_id.split(':::')
          saved_name = parts[-1].to_s.force_encoding("UTF-8")
          saved_index = parts[-2].to_i
        else
          parts = unique_id.split('_')
          saved_name = parts[-1].to_s.force_encoding("UTF-8")
          saved_index = parts[-2].to_i
        end
  
        puts "  -> [LazyLoad] Activating plugin: #{plugin_filename}"
        
        loaded_toolbar_data = _load_capture_and_cache_specific(plugin_filename, toolbar_name)
  
        unless loaded_toolbar_data
          UI.messagebox("加载失败：无法找到插件文件 #{plugin_filename}")
          return
        end
  
        # --- 阶段 3: 加载后重试 (Retry) ---
        
        # 3.1 再次尝试通过旧 ID 查找
        cmd = InkStone::PluginsManager::ToolbarSandbox.get_command_by_id(unique_id)
        if cmd
          puts "  -> [Success] Loaded and executed via ID."
          cmd.proc.call
          return
        end
  
        # 3.2 终极救援模式: 物理工具栏三重降级匹配
        puts "  -> [Warning] ID changed or missing. Attempting physical toolbar lookup..."
        
        found_toolbar = nil
        ObjectSpace.each_object(UI::Toolbar) do |t| 
          begin
            if t.name.force_encoding("UTF-8") == toolbar_name.force_encoding("UTF-8")
              found_toolbar = t
              break 
            end
          rescue; end
        end

        unless found_toolbar
          UI.messagebox("无法执行：插件已加载，但在内存中找不到工具栏 '#{toolbar_name}'。")
          return
        end

        current_items = []
        found_toolbar.each { |item| current_items << item if item.is_a?(UI::Command) }
        
        target_cmd = nil
        found_index = nil

        # 核心算法：基于拆解名称的三重降级匹配
        if saved_name != "==Unnamed==" && !saved_name.empty?
          # 策略 1: 完美匹配 tooltip
          found_index = current_items.find_index { |c| c.tooltip.to_s.strip.force_encoding("UTF-8") == saved_name }
          # 策略 2: 次级匹配 menu_text
          found_index ||= current_items.find_index { |c| c.menu_text.to_s.strip.force_encoding("UTF-8") == saved_name }
        end
        
        # 策略 3: 绝对兜底 - 当未命名或名称匹配全失败时，按记录的索引强行触发
        if found_index.nil?
          puts "  -> ⚠️ 名称匹配全部失败，触发(策略3)索引 #{saved_index} 兜底..."
          found_index = saved_index if current_items[saved_index]
        end

        if found_index && current_items[found_index]
          target_cmd = current_items[found_index]
          puts "  -> [Rescued] Found command at index #{found_index}!"
          
          # 既然是无感抽取 ID 救援，我们就不需要再去改映射表了，直接执行
          Sketchup.active_model.active_view.invalidate rescue nil
          UI.start_timer(0.01, false) do
            begin
              target_cmd.proc.call
            rescue => e
              puts "  -> ❌ 插件内部执行报错: #{e.message}"
            end
          end
          return
        end

        UI.messagebox("无法执行：未能定位到该命令。\n可能插件更新导致工具栏结构发生了改变。")   
      end

      def open_add_system_toolbar_dialog(box_id)
        # 1. 呼叫底层的独立数据引擎获取大一统图鉴
        all_toolbars_with_icons = _prepare_all_toolbars_data()
        
        # 2. 准备基础设置与清单
        box_manifest = @config_manager.load_box_manifest(box_id)
        added_names = box_manifest ? box_manifest[:toolbar_order] : []
        settings = @config_manager.load_settings
      
        # 3. 组装发送给旧版对话框的 payload
        initial_data = {
          box_id: box_id,
          box_name: box_manifest ? box_manifest[:box_name] : "当前工具集", 
          all_toolbars_data: all_toolbars_with_icons,
          added_toolbar_names: added_names,
          settings: settings,
          has_ink_support: _has_ink_support?
        }
        
        # 4. 显示对话框 (如果你还有其他地方比如快捷键映射依赖它，它依然完美工作)
        @add_system_toolbar_dialog ||= AddSystemToolbarDialog.new(self)
        @add_system_toolbar_dialog.show(initial_data)
      end

      def _has_ink_support?
        !!(defined?(::InkToolbar::API) || defined?(::InkStone::InkToolbar))
      end

      # 调用 InkToolbar API 创建新工作流并添加到当前工具集
      def create_ink_workflow(data)
        return unless defined?(::InkToolbar::API)

        new_name = data['name']
        box_id = data['box_id']
        return unless new_name && box_id

        ::InkToolbar::API.create_and_edit_workflow(new_name)
        @config_manager.add_toolbars_to_box_order(box_id, [new_name])
        open_add_system_toolbar_dialog(box_id) unless data['from_manager']
      end

      def update_system_toolbars_in_box(box_id, changes)
        names_to_add = changes['add']
        names_to_remove = changes['remove']
      
        # 执行添加和移除
        @config_manager.add_toolbars_to_box_order(box_id, names_to_add) unless names_to_add.empty?
        @config_manager.remove_toolbars_from_box_order(box_id, names_to_remove) unless names_to_remove.empty?
        
        # 刷新主UI
        request_box_content(box_id, true, true)

        # (#) 如果卸载/管理面板是打开的，也刷新它
        if @uninstaller_dialog && @uninstaller_dialog.is_visible?
            request_collection_details(box_id)
        end
      end

      # 1. 修复崩溃 Bug
      # 在 Ink_controller.rb 中修改 request_all_system_toolbars
      def request_all_system_toolbars
        all_toolbars = []
        internal_names = Set.new
        if defined?(::InkToolbar::API)
          begin
            wfs = ::InkToolbar::API.get_all_workflows || []
            wfs.each { |w| internal_names.add(w[:name] || w['name']) }
          rescue; end
        end
        if defined?($one_custom_toolbars) && $one_custom_toolbars.is_a?(Enumerable)
          $one_custom_toolbars.each { |name| internal_names.add(name) }
        end

        # --- 2. 建立“脚本文件名 -> 插件友好名称”的全局映射表 ---
        # 这是一个双保险映射，确保无论是安装的还是散装的都能找到名字
        filename_to_name = {}
        plugin_cache = {} # 提前声明，供后续步骤复用
        begin
          db = @config_manager.instance_variable_get(:@db)
          
          # A. 从安装记录中获取 (针对由 RBZ 安装的插件)
          # 注意：这里仅作名字映射，利用 tracked_plugins 的关系绑定是合理的
          query_installed = <<-SQL
            SELECT tp.loader_script_name, ir.name 
            FROM tracked_plugins tp
            JOIN install_records ir ON tp.install_id = ir.id
          SQL
          db.execute(query_installed).each do |row|
            filename_to_name[row['loader_script_name']] = row['name']
          end
          
          # B. 从插件缓存中补充 (针对手动检测到的散装插件)
          plugin_cache = @config_manager.load_cached_plugins_info
          plugin_cache.each do |loader_sym, cached_data|
            loader_str = loader_sym.to_s
            # 如果 A 路径没找到名字（即不是 RBZ 安装的），则尝试从缓存 JSON 中提取
            filename_to_name[loader_str] ||= (cached_data[:name] || cached_data['name'])
          end
        rescue => e
          puts "青砚集: 预加载插件名称映射失败: #{e.message}"
        end

        # --- 3. 构建工具栏归属映射表 (全面转向 plugin_cache) ---
        owned_toolbars_map = {}
        begin
          # 遍历刚刚加载的 plugin_cache，不再查询 tracked_plugins 表
          plugin_cache.each do |loader_sym, cached_data|
            loader_str = loader_sym.to_s
            
            # 获取格式化的显示名称：插件名称 [文件名]
            friendly_name = filename_to_name[loader_str] || "未命名插件"
            display_info = "#{friendly_name} [#{loader_str}]"
            
            # 兼容性提取工具栏名称 (优先 toolbars_atomic，次选 toolbars，兜底 previews)
            tbs = []
            if cached_data[:toolbars_atomic] && !cached_data[:toolbars_atomic].empty?
              tbs = cached_data[:toolbars_atomic].map { |t| t[:name] || t["name"] }
            elsif cached_data[:toolbars] && !cached_data[:toolbars].empty?
              tbs = cached_data[:toolbars]
            elsif cached_data[:captured_toolbars] && !cached_data[:captured_toolbars].empty?
              tbs = cached_data[:captured_toolbars]
            elsif cached_data[:toolbar_previews].is_a?(Hash)
              tbs = cached_data[:toolbar_previews].keys.map(&:to_s)
            end
            
            # 记录该脚本拥有的所有工具栏归属
            tbs.compact.uniq.each do |tb_name|
              owned_toolbars_map[tb_name] = display_info
            end
          end
        rescue => e
          puts "查询已占用工具栏失败: #{e.message}"
        end

        # --- 4. 遍历内存中的所有工具栏并执行过滤 ---
        system_blacklist = ["Standard", "Drawing", "Edit", "Construction", "Camera", "Walkthrough", "Getting Started", "Measurements", "Principal", "Sandbox Tools", "Sections", "Shadows", "Solid Tools", "Styles", "Tags", "Views", "Warehouse", "青砚集", "标准", "绘图", "测量", "主要", "视图"]
        
        # 结合 ObjectSpace 和 前置拦截器池
        all_toolbar_instances = []
        ObjectSpace.each_object(UI::Toolbar) { |t| all_toolbar_instances << t }
        if defined?(::InkStone::ToolbarCatcher)
          all_toolbar_instances.concat(::InkStone::ToolbarCatcher.captured_toolbars.values)
        end
        
        # 使用 uniq 避免将 ObjectSpace 中还活着的与拦截器中的重复处理
        all_toolbar_instances.uniq.each do |t|
          name = t.name
          next if name.nil? || name.empty?
          
          # 过滤系统黑名单和兄弟插件专用工具栏
          next if system_blacklist.include?(name) || internal_names.include?(name)

          all_toolbars << {
            name: name,
            owner_display: owned_toolbars_map[name] # 如果为 nil，说明该工具栏尚未分配或离线
          }
        end

        # 排序并去重回传
        all_toolbars = all_toolbars.uniq { |t| t[:name] }.sort_by { |t| t[:name] }
        @uninstaller_dialog.call_js('app.handleAllSystemToolbars', all_toolbars) if @uninstaller_dialog
      end

      # 2. 补全保存逻辑
      def save_manual_toolbar_mapping(data)
        loader_name = data['loader_name']
        selected_tbs = data['toolbars'] || []
        
        return unless loader_name
        
        puts "青砚集: 正在手动保存插件 '#{loader_name}' 的工具栏清单: #{selected_tbs}"
        
        # --- 实时捕获预览图 (最多10个图标) ---
        preview_data = {}
        unless selected_tbs.empty?
          # 使用 Sandbox 获取当前已加载的工具栏详细数据
          captured_objs, _ = @toolbar_sandbox.capture_existing_toolbars_by_name(selected_tbs, {})
          
          captured_objs.each do |tb_data|
            # 提取前 10 个图标的 Base64 字符串
            icons = (tb_data[:icons] || []).take(10).map { |i| i[:icon_data_uri] }.compact
            preview_data[tb_data[:name]] = icons unless icons.empty?
          end
        end
      
        # 调用刚才在 ConfigManager 中创建的统一更新方法
        @config_manager.update_plugin_manual_data(loader_name, selected_tbs, preview_data)
        
        # 刷新管理面板数据，让用户立即看到变化
        request_unified_plugin_view if @uninstaller_dialog&.is_visible?
      end

      # ========================================================================
      # 增强版：统一命令执行入口 (修复了立即匹配时指示器不回绿的 Bug)
      # ========================================================================
      def execute_captured_command(unique_id)
        puts "[Execute] 用户点击 ID: #{unique_id}"

        # 新增：快速拦截，纯 UI 布局元素直接丢弃
        if unique_id.to_s.include?("page_separator") || unique_id.to_s.include?("separator")
          puts "  -> [Intercept] 忽略纯布局元素点击。"
          return
        end
        
        @command_map ||= {}
        target_index = 0
        target_toolbar = nil
        target_name = nil 
        plugin_filename = nil

        # 1. API 直达处理 (InkToolbar)
        if unique_id.to_s.start_with?("INK_")
          ink_id = unique_id.sub("INK_", "")
          if defined?(::InkToolbar::API)
            _trigger_highlight_logic(unique_id)
            ::InkToolbar::API.execute_command(ink_id)
            return
          end
        end

        # 2. 内存直达
        command_data = @captured_command_cache[unique_id]
        if command_data && command_data[:command]
          _trigger_highlight_logic(unique_id)
          _safe_execute(command_data[:command])
          _sync_plugin_live_status(unique_id, true) 
          return
        end

        # 3. 解析 ID 获取救援信息
        if unique_id.include?(":::|:::")
          parts = unique_id.split(":::|:::")
          target_toolbar = parts[0]
          target_index   = parts[1].to_i
          target_name    = parts[2] # <--- 这里提取出来的就是最强名称
        else
          parts = unique_id.split('_')
          if parts.length >= 3
            target_name    = parts.last
            target_index   = parts[-2].to_i rescue 0
            target_toolbar = parts[0...-2].join('_') 
          end
        end

        if target_toolbar && target_name
          # --- 救援步骤 A: 发起加载 ---
          lazy_info = @command_map[unique_id]
          plugin_filename = (lazy_info && lazy_info[:path]) ? lazy_info[:path] : @config_manager.find_plugin_by_toolbar_name(target_toolbar)
      
          loaded_toolbar_data = nil
          if plugin_filename && plugin_filename != "InkToolbar" && plugin_filename != "Unknown"
            puts "   -> [Rescue] 发起物理加载: #{plugin_filename}"
            loaded_toolbar_data = _load_capture_and_cache_specific(plugin_filename, target_toolbar)
          end
      
          # --- 救援步骤 B: 尝试立即匹配 ---
          @captured_command_cache.merge!(@toolbar_sandbox.capture_current_commands)
          # 注意看这里传的参数：用 target_name 代替了以前的 target_tooltip
          success = _attempt_match_and_execute(target_toolbar, target_name, target_index, unique_id)
      
          if success
            puts "[Rescue] 立即匹配成功！"
            if loaded_toolbar_data.is_a?(Hash)
              _refresh_ui_for_updated_toolbar(target_toolbar, loaded_toolbar_data)
            end
            _sync_plugin_live_status(unique_id, true)
          else
            # --- 救援步骤 C: 立即匹配失败，启动执行 Watchdog ---
            puts "[Rescue] 启动执行 Watchdog: #{target_toolbar}"
            trigger_delayed_command_execution(target_toolbar, target_name, target_index, unique_id)
          end
        else
          UI.messagebox("无效的 ID 格式。")
        end
      end

      # --- [修改后] 执行级轮询：仅负责等待并执行 ---
      def trigger_delayed_command_execution(target_toolbar, target_name, target_index, original_id, count = 0)
        if count > 6
          UI.messagebox("救援失败：无法定位命令 '#{target_name}'。")
          return
        end
      
        UI.start_timer(0.5, false) do
          @captured_command_cache.merge!(@toolbar_sandbox.capture_current_commands)
      
          if _attempt_match_and_execute(target_toolbar, target_name, target_index, original_id)
            puts "[Command Watchdog] 延迟匹配并执行成功！"
            _sync_plugin_live_status(original_id, true) 
          else
            trigger_delayed_command_execution(target_toolbar, target_name, target_index, original_id, count + 1)
          end
        end
      end

      # --- 核心底层方法：物理工具栏三重降级匹配与执行 ---
      def _attempt_match_and_execute(toolbar_name, target_name, target_index, original_id)
        found_toolbar = nil
        ObjectSpace.each_object(UI::Toolbar) do |t| 
          begin
            if t.name.force_encoding("UTF-8") == toolbar_name.force_encoding("UTF-8")
              found_toolbar = t
              break 
            end
          rescue; end
        end

        return false unless found_toolbar

        current_items = []
        found_toolbar.each { |item| current_items << item if item.is_a?(UI::Command) }
        
        target_cmd = nil
        found_index = nil
        saved_name = target_name.to_s.force_encoding("UTF-8")

        # 核心算法：三重降级匹配 (一个 saved_name，双重对比)
        if !saved_name.empty? && saved_name != "==Unnamed=="
          # 策略 1: 用它去匹配物理命令的 tooltip
          found_index = current_items.find_index { |c| c.tooltip.to_s.strip.force_encoding("UTF-8") == saved_name }
          
          # 策略 2: 如果没匹配到，用同一个名字去匹配物理命令的 menu_text
          found_index ||= current_items.find_index { |c| c.menu_text.to_s.strip.force_encoding("UTF-8") == saved_name }
        end
        
        # 策略 3: 绝对兜底 - 按索引强行按下按钮
        if found_index.nil?
          found_index = target_index if current_items[target_index]
        end

        if found_index && current_items[found_index]
          target_cmd = current_items[found_index]

          # 执行命令
          Sketchup.active_model.active_view.invalidate rescue nil
          UI.start_timer(0.01, false) do
            begin
              _trigger_highlight_logic(original_id)
              _safe_execute(target_cmd)
            rescue => e
              puts "  -> ❌ 匹配执行报错: #{e.message}"
            end
          end
          return true 
        end

        false 
      end

      # 新增辅助方法：强制同步前端图标指示器状态
      def _sync_plugin_live_status(unique_id, is_live)
        @dialog_manager.call_js("app.updatePluginLiveStatus", {
          unique_id: unique_id,
          is_live: is_live
        })
      end

      # --- 辅助：安全执行并聚焦 ---
      def _safe_execute(cmd_obj)
        begin
          cmd_obj.proc.call
          UI.start_timer(0, false) { Sketchup.focus }
        rescue => e
          UI.messagebox("执行命令时发生错误：\n#{e.message}")
          puts "Command execution error: #{e.message}\n#{e.backtrace.join("\n")}"
        end
      end

      # =========================================================
      # 跨插件大一统双向高亮同步系统
      # =========================================================
      
      def _trigger_highlight_logic(unique_id)
        if defined?(::InkToolbar) && ::InkToolbar.respond_to?(:track_hud_command_state)
          ink_uid = encode_for_ink(unique_id)
          ::InkToolbar.track_hud_command_state(ink_uid)
          start_highlight_sync_timer
        else
          @dialog_manager.call_js("app.triggerFallbackHighlight", unique_id)
        end
      end

      def start_highlight_sync_timer
        return if @highlight_sync_timer
        @last_highlighted_ink_uids = []

        @highlight_sync_timer = UI.start_timer(0.2, true) do
          unless @dialog_manager.is_visible?
            UI.stop_timer(@highlight_sync_timer)
            @highlight_sync_timer = nil
            next
          end

          if defined?(::InkToolbar)
            p_id = ::InkToolbar.instance_variable_get(:@ink_persistent_cmd_id)
            e_id = ::InkToolbar.instance_variable_get(:@ink_ephemeral_cmd_id)
            e_time = ::InkToolbar.instance_variable_get(:@ink_ephemeral_fade_end)
            win_reg = ::InkToolbar.instance_variable_get(:@ink_window_registry) || {}

            current_uids = []
            current_uids.concat(decode_from_ink(p_id)) if p_id
            if e_id && e_time && Time.now.to_f < e_time
              current_uids.concat(decode_from_ink(e_id))
            end
            win_reg.each_key do |w_cmd_id|
              current_uids.concat(decode_from_ink(w_cmd_id))
            end

            current_uids.compact!
            current_uids.uniq!

            if current_uids != @last_highlighted_ink_uids
              @last_highlighted_ink_uids = current_uids.dup
              @dialog_manager.call_js("app.syncHighlights", current_uids)
            end
          end
        end
      end

      def create_tab(data)
        success = @config_manager.create_tab(data['name'], data['emoji'])
        refresh_all_dialogs if success
      end
      
      def rename_tab(id, new_name, new_emoji)
        success = @config_manager.rename_tab(id, new_name, new_emoji)
        refresh_all_dialogs if success
      end

      def delete_tab(tab_id)
        # 此方法在新的 ConfigManager 中已包含正确逻辑，无需修改
        success = @config_manager.delete_tab(tab_id)
        refresh_all_dialogs if success
      end

      def delete_tab_and_contents(tab_id)
        # 此方法在新的 ConfigManager 中已包含正确逻辑，无需修改
        success = @config_manager.delete_tab_and_contents(tab_id)
        refresh_all_dialogs if success
      end

      # 新方法：由前端调用，用于创建插件集 (Collection)
      def create_collection(data)
        success = @config_manager.create_collection(data['name'], data['tab_id'], data['subtitle']) 
        if success
          # 刷新主UI (原始逻辑)
          request_initial_data
          
          # 同时刷新插件管理面板
          if @uninstaller_dialog && @uninstaller_dialog.is_visible?
            latest_data = @config_manager.get_display_data
            @uninstaller_dialog.call_js('app.loadInitialData', latest_data)
          end
        end
      end
      
      # 新方法：由前端调用，用于创建沙箱 (Sandbox)
      def create_sandbox(data)
        success = @config_manager.create_sandbox(data['name'], data['tab_id'], data['subtitle'])
        if success
          # 刷新主UI (原始逻辑)
          request_initial_data
          
          # 同时刷新插件管理面板
          if @uninstaller_dialog && @uninstaller_dialog.is_visible?
            latest_data = @config_manager.get_display_data
            @uninstaller_dialog.call_js('app.loadInitialData', latest_data)
          end
        end
      end
      
      def rename_box(id, new_name, new_subtitle = nil, refresh: true)
        # 直接将 new_subtitle (可能为 nil) 传递给 ConfigManager 即可
        success = @config_manager.rename_box(id, new_name, new_subtitle)
        if success && refresh
          refresh_all_dialogs
        end
        return success
      end

      def delete_box(box_id)
        # 1. 首先从 ConfigManager 获取 box 的类型
        display_data = @config_manager.get_display_data
        box_data = display_data.dig(:boxes, box_id.to_sym)

        unless box_data
          UI.messagebox("删除失败：未找到指定的项目。")
          return false
        end

        success = false
        if box_data[:type] == 'collection'
          # --- 路径A：删除工具集 ---
          # 工具集是纯数据库记录，可以直接安全删除
          puts "青砚集: 正在删除工具集 (纯数据库操作)..."
          success = @config_manager.delete_box(box_id)

        elsif box_data[:type] == 'sandbox'
          # --- 路径B：删除插件包 ---
          # 插件包涉及物理文件夹，需要使用安全的“移动到垃圾桶”逻辑
          puts "青砚集: 正在删除插件包 (移动到 .trash)..."
          box_path = @config_manager.get_box_path(box_id)
          
          if Dir.exist?(box_path)
            trash_path = File.join(@config_manager.plugins_path, ".trash")
            FileUtils.mkdir_p(trash_path) unless Dir.exist?(trash_path)
            
            begin
              # 将文件夹移动到垃圾桶，而不是直接删除
              destination = File.join(trash_path, "#{box_id}_#{Time.now.to_i}")
              FileUtils.mv(box_path, destination)
              
              # 只有在移动成功后，才从数据库中删除记录
              success = @config_manager.delete_box(box_id)
            rescue => e
              UI.messagebox("删除插件包文件夹失败，请检查文件夹权限。\n路径: #{box_path}\n错误: #{e.message}")
              success = false
            end
          else
            # 如果文件夹本就不存在，那么直接删除数据库记录即可
            success = @config_manager.delete_box(box_id)
          end
        end

        # 清理会话缓存
        @session_toolbars_cache.delete(box_id) if success

        # 刷新所有UI
        refresh_all_dialogs if success
        
        return success
      end

      def save_tab_order(ordered_ids)
        # 核心的保存逻辑不变
        @config_manager.save_tab_order(ordered_ids)
        
        # 调用同步方法来刷新所有界面
        # 这样无论是在主界面还是管理面板中排序，两个界面都会同步更新
        refresh_all_dialogs
      end

      def save_box_order(data)
        tab_id = data['tab_id']
        box_ids = data['box_ids']
        return unless tab_id && box_ids
        
        # 保存排序的核心逻辑不变
        @config_manager.save_box_order(tab_id, box_ids)
        
        # 调用新的同步方法来刷新所有界面
        refresh_all_dialogs
      end

      def save_toolbar_order(box_id, toolbar_names)
        @config_manager.save_toolbar_order(box_id, toolbar_names)
        refresh_all_dialogs
      end
      
      def set_box_icon(box_id)
        @current_box_id_for_icon = box_id
        toolbars_data = _get_toolbars_for_box(box_id)
      
        if toolbars_data && !toolbars_data.empty?
          icons_data = toolbars_data.flat_map do |toolbar|
            (toolbar[:icons] || []).map do |icon|
              next if icon[:icon_data_uri].nil?
              { name: icon[:tooltip], data_uri: icon[:icon_data_uri] }
            end
          end.compact.uniq { |icon| icon[:data_uri] }
      
          if !icons_data.empty?
            # 直接从数据库获取 settings
            settings = @config_manager.load_settings
            initial_data = { icons_data: icons_data, settings: settings }
            
            @icon_picker_dialog ||= IconPickerDialog.new(self)
            @icon_picker_dialog.show(initial_data)
          else
            browse_for_icon_manually
          end
        else
          browse_for_icon_manually
        end 
      end

      # 公开方法：供右键菜单使用 (V2: 加锁保护)
      def install_plugin_to_sandbox(box_id)
        # 1. 锁检查
        if @is_installing_with_deps
          puts "[INFO] 安装锁已激活，本次沙箱右键安装请求被忽略。"
          return
        end
        @is_installing_with_deps = true
      
        # 2. 打开文件选择框
        rbz_path = UI.openpanel("为沙箱选择要安装的插件包", "", "*.rbz")
        
        unless rbz_path
          @is_installing_with_deps = false
          return
        end
        
        # 3. 执行逻辑
        begin
          _execute_install_to_sandbox(box_id, rbz_path)
        ensure
          @is_installing_with_deps = false
        end
      end

      # 全新方法：从系统中完整卸载一个插件
      def uninstall_plugin_from_system(install_id)
        registry = @config_manager.load_install_registry
        entry = registry[install_id.to_sym]
        return unless entry
        
        result = UI.messagebox("您确定要卸载插件安装包 '#{entry[:rbz_name]}' 吗？\n此操作将删除其所有文件和工具栏引用，且无法撤销。", MB_YESNO)
        return if result == IDNO
        
        plugins_root = Sketchup.find_support_file('Plugins')
        
        # 1. 删除物理文件
        (entry[:root_items] || []).each do |item|
          path_to_delete = File.join(plugins_root, item)
          FileUtils.rm_rf(path_to_delete) if File.exist?(path_to_delete) || Dir.exist?(path_to_delete)
        end
        
        # 2. 清理所有插件集中的工具栏引用
        toolbars_to_remove = (entry[:tracked_loaders] || []).flat_map { |loader| loader[:captured_toolbars] }.uniq
        @config_manager.remove_toolbars_from_all_collections(toolbars_to_remove) unless toolbars_to_remove.empty?
        
        # 3. 从注册表中删除记录
        registry.delete(install_id.to_sym)
        @config_manager.save_install_registry(registry)
        
        UI.messagebox("插件 '#{entry[:rbz_name]}' 已成功卸载.\n建议重启SketchUp以确保环境干净.")
        
        # 刷新UI
        request_unified_plugin_view if @uninstaller_dialog&.is_visible?
      end

      # ==========================================
      # 独立环境部署与系统关联模块
      # ==========================================

      def save_sidebar_autohide_setting(is_enabled)
        @config_manager.save_setting('sidebarAutoHide', is_enabled)
      end

      # 新增：控制器调用数据库存入显示模式
      def save_tab_display_mode(mode)
        @config_manager.save_setting('tabDisplayMode', mode)
      end

      def save_sidebar_position(position)
        @config_manager.save_setting('sidebarPosition', position)
      end

      def save_setting(data)
        key = data['key'].to_sym
        value = data['value']
        @config_manager.save_setting(key, value)
        
        # 保存设置后，通知所有打开的界面刷新以应用更改
        refresh_all_dialogs
      end

      def remember_current_dialog_width
        dialog = @dialog_manager.instance_variable_get(:@dialog)
        return unless dialog && dialog.visible?
      
        # 获取当前的逻辑宽度
        current_width, _ = dialog.get_size
      
        # 保存宽度设置
        save_setting({'key' => 'rememberedDialogWidth', 'value' => current_width})
      
        # (可选) 可以加一个简单的提示
      
        # 保存后立即刷新UI，主要是为了更新右键菜单的显示
        refresh_all_dialogs 
      end

      def restore_remembered_dialog_width
        dialog = @dialog_manager.instance_variable_get(:@dialog)
        return unless dialog && dialog.visible?
      
        # 加载设置
        settings = @config_manager.load_settings
        saved_width = settings[:rememberedDialogWidth]
      
        # 检查是否存在有效的宽度值 (需要是数字且大于0)
        if saved_width.is_a?(Numeric) && saved_width > 0
          # 获取当前高度，保持高度不变
          _, current_height = dialog.get_size
      
          puts "青砚集: 正在恢复窗口宽度到: #{saved_width} px" # 调试信息
          dialog.set_size(saved_width.to_i, current_height)
        else
          puts "青砚集: 未找到有效的已记忆宽度。" # 调试信息
          # (可选) 可以在这里加一个提示给用户
        end
      end

      def clear_remembered_dialog_width
        # 调用已有的 save_setting 方法，将宽度值设为 nil
        save_setting({'key' => 'rememberedDialogWidth', 'value' => nil})
        # (可选) 可以加一个简单的提示
        # 刷新UI，主要是为了更新右键菜单的显示状态
        refresh_all_dialogs
      end

      # 新增方法：获取当前宽度
      def get_current_dialog_width
        # 调用 DialogManager 获取宽度
        current_width = @dialog_manager.get_width
        # 将宽度通过 JS 回调函数返回给前端
        # 我们约定一个回调函数名，例如 app.handleCurrentWidthResponse
        @dialog_manager.call_js('app.handleCurrentWidthResponse', current_width)
      end

      # 新增方法：设置指定宽度
      def set_dialog_width(target_width)
        # 调用 DialogManager 设置宽度
        @dialog_manager.set_width(target_width)
      end

      def move_box_to_tab(data)
        success = @config_manager.move_box_to_tab(data['box_id'], data['source_tab_id'], data['dest_tab_id'])
        refresh_all_dialogs if success
      end

      def open_settings_dialog
        if @settings_dialog && @settings_dialog.is_visible?
          @settings_dialog.bring_to_front
        else
          # 不再准备和发送任何数据
          @settings_dialog = SettingsDialog.new(self)
          @settings_dialog.show
        end
      end

      # 新方法：打开插件管理面板并聚焦到“已装插件”
      def open_uninstaller_for_installed
        @uninstaller_dialog ||= UninstallerDialog.new(self)
        @uninstaller_dialog.show('unified') # 传递 'unified' 标识
        perform_background_data_sync
      end

      def request_manager_data
        return unless @uninstaller_dialog && @uninstaller_dialog.is_visible?
        data = @config_manager.get_display_data
        @uninstaller_dialog.call_js('app.loadInitialData', data)
      end
      
      # V6: 加入 manifest 自动清理机制 (V2 - 增强文件夹关联逻辑)
      def request_uninstallable_items(box_id)
        box_path = @config_manager.get_box_path(box_id)
        
        items_to_display = []
        processed_scripts = Set.new

        # 1. 从新的 sandbox_plugins 表中获取所有已安装的插件包信息
        sandbox_installs = @config_manager.get_plugins_for_sandbox(box_id)
        
        sandbox_installs.each do |install_record|
          display_info = install_record[:display_info]
          (display_info[:contained_plugins] || []).each do |p_info|
            processed_scripts.add(p_info[:loader_script_name])
          end

          items_to_display << {
            id: install_record[:id],
            type: 'managed', # 这是前端需要的类型
            rbz_name: install_record[:rbz_name],
            contained_plugins: display_info[:contained_plugins] || []
          }
        end

        # 2. (保持) 扫描未被追踪的散装插件
        all_scripts_on_disk = Dir.glob(File.join(box_path, "*.{rb,rbs,rbe}"))
        all_scripts_on_disk.each do |script_path|
          script_basename = File.basename(script_path)
          next if processed_scripts.include?(script_basename) # 跳过已管理的
    
          item_data = nil
          # 优先从临时缓存获取数据
          if @temporary_plugin_data_cache.key?(script_path)
            cached_live_data = @temporary_plugin_data_cache[script_path]
            item_data = {
              **cached_live_data, # 使用缓存中的实时数据
              type: 'loose',
              is_temporarily_loaded: true # 添加标记
              # captured_toolbars 已经在 cached_live_data 中
            }
            # 确保关键字段存在，即使缓存数据不完整
            item_data[:name] ||= File.basename(script_basename, '.*')
            item_data[:loader_script_name] ||= script_basename
            item_data[:script_path] ||= script_path
    
          else
            # 如果缓存中没有，才执行文件分析
            item_data = identify_single_root_plugin(script_path) #
            item_data[:type] = 'loose'
            item_data[:is_temporarily_loaded] = false # 未临时加载
            # 从文件分析获取的工具栏信息通常为空或不可靠，可以设为空数组
            item_data[:captured_toolbars] = []
          end
    
          items_to_display << item_data
        end
        
        box_manifest = @config_manager.load_box_manifest(box_id)
        data_to_send = { items: items_to_display, load_on_startup: box_manifest[:load_on_startup] }
        @uninstaller_dialog.call_js('app.displaySandboxView', data_to_send) if @uninstaller_dialog&.is_visible?
      end

      def delete_shortcut(box_id, shortcut_id)
        # ConfigManager中已有的remove_plugin_entry方法可以通用
        success = @config_manager.remove_plugin_entry(box_id, shortcut_id)
        request_uninstallable_items(box_id) if success
      end

      def uninstall_managed_plugin(box_id, install_id)
        # 核心重构开始

        # --- 步骤 1: (保持) 获取要卸载的插件包信息 ---
        all_box_plugins = @config_manager.get_plugins_for_sandbox(box_id)
        entry_to_remove = all_box_plugins.find { |p| p[:id] == install_id }
        return unless entry_to_remove

        rbz_name = entry_to_remove[:rbz_name] || "选定的插件包"
        result = UI.messagebox("您确定要卸载插件安装包 '#{rbz_name}' 吗？\n此操作将删除其包含的所有文件，且无法撤销。", MB_YESNO)
        return if result == IDNO

        # --- 步骤 2: (全新) 智能分析要删除和要保留的文件 ---
        box_path = @config_manager.get_box_path(box_id)
        items_to_delete_paths = [] # 存完整路径
        items_to_keep_names = []   # 存相对名称

        # 2a. 获取沙箱内所有其他插件的信息
        all_box_plugins = @config_manager.get_plugins_for_sandbox(box_id)
        other_plugins = all_box_plugins.reject { |p| p[:id] == install_id }

        # 2b. 遍历此插件包的所有根文件/文件夹
        (entry_to_remove.dig(:display_info, :root_items) || []).each do |item_name|
          full_path = File.join(box_path, item_name)
          next unless File.exist?(full_path) || Dir.exist?(full_path) # 只处理存在的项

          is_script = item_name.match?(/\.(rb|rbs|rbe)$/i)
          is_folder = Dir.exist?(full_path)
          is_shared = false

          # 检查是否被沙箱内其他插件共享
          other_plugins.each do |other_p|
            other_display_info = other_p[:display_info] || {}
            # 检查 root_items
            if (other_display_info[:root_items] || []).include?(item_name)
              is_shared = true
              break
            end
            # 检查 contained_plugins (脚本的 loader_script_name 和 associated_folder)
            (other_display_info[:contained_plugins] || []).each do |cp|
              if (is_script && cp[:loader_script_name] == item_name) || (is_folder && cp[:associated_folder] == item_name)
                is_shared = true
                break
              end
            end
            break if is_shared # 如果已确认共享，无需再检查其他插件
          end

          if is_shared
            items_to_keep_names << item_name # 被共享，加入保留列表
          else
            items_to_delete_paths << full_path # 未被共享，加入删除列表
          end
        end

        # --- 步骤 3: (修改) 执行安全删除 ---
        failed_paths = safely_delete_plugin_items(items_to_delete_paths)

        if failed_paths.empty?
          @config_manager.remove_sandbox_plugin_record(install_id)
          
          # --- 步骤 4: (全新) 根据是否有保留项，显示不同的成功信息 ---
          success_message = "插件包 '#{rbz_name}' 已成功卸载。"
          if !items_to_keep_names.empty?
             # 区分脚本和文件夹报告
             kept_scripts = items_to_keep_names.select { |n| n.match?(/\.(rb|rbs|rbe)$/i) }
             kept_folders = items_to_keep_names.reject { |n| n.match?(/\.(rb|rbs|rbe)$/i) }
             if !kept_scripts.empty?
               success_message += "\n\n注意：以下共享脚本文件因仍被此插件包内其他插件使用而予以保留：\n- #{kept_scripts.join("\n- ")}"
             end
             if !kept_folders.empty?
               success_message += "\n\n注意：以下共享文件夹因仍被此插件包内其他插件使用而予以保留：\n- #{kept_folders.join("\n- ")}"
             end
          end
          UI.messagebox(success_message)

          request_uninstallable_items(box_id)
        else
          error_message = "插件包 '#{rbz_name}' 部分文件无法删除...\n" + failed_paths.map { |p| File.basename(p) }.join("\n")
          UI.messagebox(error_message)
          request_uninstallable_items(box_id)
        end
        
      end

      # 替换整个 uninstall_single_plugin_from_sandbox 方法
      def uninstall_single_plugin_from_sandbox(data)
        sandbox_id = data['sandbox_id']
        managed_plugin_id = data['plugin_id'] # 这是 RBZ 记录的 ID
        loader_script_name = data['loader_script_name']
      
        unless sandbox_id && managed_plugin_id && loader_script_name
          puts "[ERROR] uninstall_single_plugin_from_sandbox: Missing parameters."
          return
        end
      
        box_path = @config_manager.get_box_path(sandbox_id)
        script_path = File.join(box_path, loader_script_name)
      
        items_to_delete = [script_path] # 脚本本身肯定要尝试删除
        folder_path_to_delete = nil
        associated_folder_name = nil
        source_info = "未知来源" # 用于调试
      
        # --- 关联文件夹查找逻辑 ---
        begin
          # 优先级 1 & 2: 尝试从数据库记录中获取安装时记录的文件夹名称
          # 调用 get_sandbox_plugin_record 获取对应 RBZ 包的记录
          managed_entry = @config_manager.get_sandbox_plugin_record(managed_plugin_id)
          if managed_entry && managed_entry[:display_info] && managed_entry[:display_info][:contained_plugins]
             # 在 contained_plugins 数组中查找当前脚本的信息
             plugin_details = managed_entry[:display_info][:contained_plugins].find { |cp| cp[:loader_script_name] == loader_script_name }
             # 如果找到了记录，并且其中包含 :associated_folder 键，则使用它
             if plugin_details && plugin_details[:associated_folder]
               associated_folder_name = plugin_details[:associated_folder]
               source_info = "数据库记录(安装时分析)" # 明确来源
               puts "  - Found associated folder name from DB record: #{associated_folder_name.inspect} (Source: #{source_info})"
             else
               puts "  - DB record found, but no associated folder recorded for this script."
             end
          else
             puts "  - WARNING: Could not retrieve plugin details from DB to find associated folder."
          end
      
          # 优先级 3: 如果数据库记录中没有，则回退到启发式匹配 (作为最终手段)
          # （注意：沙箱插件通常不应依赖此方法，但作为保险）
          if associated_folder_name.nil?
            begin
              # 尝试使用 identify_single_root_plugin 进行启发式匹配
              # 注意：这个方法对于沙箱内的文件可能不准确，因为它主要设计用于 Plugins 根目录
              # 但我们仍然可以尝试获取其推断的 associated_folder (相对名称)
              entity = identify_single_root_plugin(script_path) # 传入脚本路径
              if entity && entity[:associated_folder]
                potential_folder_name = entity[:associated_folder]
                potential_path = File.join(box_path, potential_folder_name)
                if Dir.exist?(potential_path) # 确保推断出的文件夹确实存在于沙箱内
                   associated_folder_name = potential_folder_name
                   source_info = "文件名启发式匹配"
                   puts "  - Using heuristic match for associated folder: #{associated_folder_name.inspect} (Source: #{source_info})"
                end
              end
            rescue => e
              puts "  - WARNING: Heuristic match for associated folder failed: #{e.message}"
            end
          end
      
        rescue => e
           puts "  - ERROR getting associated folder info: #{e.message}"
        end
        # --- 关联文件夹查找逻辑结束 ---
      
        # --- 检查关联文件夹是否共享 ---
        is_folder_shared = false
        if associated_folder_name
          folder_path_to_delete = File.join(box_path, associated_folder_name) # 构建完整路径
          begin
            # 调用共享检查函数 (这里的逻辑是正确的，检查沙箱内其他插件是否引用同名文件夹)
            is_folder_shared = _is_folder_shared_in_sandbox(sandbox_id, managed_plugin_id, associated_folder_name, exclude_script: loader_script_name)
            puts "  - Is folder '#{associated_folder_name}' shared by others in sandbox? #{is_folder_shared}"
          rescue => e
            puts "  - ERROR checking folder share status: #{e.message}"
            is_folder_shared = true # 保守起见，如果检查出错则不删除
          end
        end
      
        # 只有当文件夹路径确定、文件夹存在且不共享时，才加入删除列表
        if folder_path_to_delete && Dir.exist?(folder_path_to_delete) && !is_folder_shared
            items_to_delete << folder_path_to_delete
            puts "  - Will attempt to delete folder (determined via #{source_info}): #{folder_path_to_delete}"
        elsif folder_path_to_delete && Dir.exist?(folder_path_to_delete) && is_folder_shared
            puts "  - Skipping deletion of shared folder (determined via #{source_info}): #{folder_path_to_delete}"
        elsif associated_folder_name # 如果有名字但路径不存在
            puts "  - Associated folder '#{associated_folder_name}' (determined via #{source_info}) not found on disk."
        else
            puts "  - No associated folder found or determined for this script."
        end
      
        # --- 执行文件删除 ---
        puts "  - Items to delete: #{items_to_delete.compact.uniq.inspect}"
        failed_paths = safely_delete_plugin_items(items_to_delete.compact.uniq)
      
        # --- 处理删除结果 ---
        if failed_paths.empty?
          puts "  - File deletion successful (or skipped shared folder)."
          # --- 更新数据库 ---
          update_successful = false # 数据库操作成功标志
          begin
            # ... (数据库更新逻辑) ...
          current_managed_entry = @config_manager.get_sandbox_plugin_record(managed_plugin_id) # 重新读取最新数据
          if current_managed_entry && current_managed_entry[:display_info]
             display_info = current_managed_entry[:display_info]
             contained_plugins = display_info[:contained_plugins] || []
             original_plugin_count = contained_plugins.length
             puts "    - Original plugin count in DB record: #{original_plugin_count}"

             # 从数组中移除插件
             contained_plugins.reject! { |cp| cp[:loader_script_name] == loader_script_name }
             plugins_actually_removed = contained_plugins.length < original_plugin_count
             puts "    - Plugins actually removed from array? #{plugins_actually_removed}"

             if contained_plugins.empty?
               # 如果是最后一个插件，删除整个 RBZ 记录
               puts "    - Last plugin removed, attempting to delete DB record #{managed_plugin_id}"
               db_op_success = @config_manager.remove_sandbox_plugin_record(managed_plugin_id)
               puts "    - DB record deletion result: #{db_op_success}"
               update_successful = db_op_success
             elsif plugins_actually_removed
               # 如果列表已更改，更新记录
               puts "    - Attempting to update DB record #{managed_plugin_id} with new plugin list..."
               display_info[:contained_plugins] = contained_plugins
               # 可选但推荐：重新计算 root_items
               display_info[:root_items] = _derive_root_items_from_contained(box_path, display_info[:contained_plugins])
               update_payload = {
                   id: managed_plugin_id,
                   rbz_name: current_managed_entry[:rbz_name],
                   display_info: display_info
               }
               db_op_success = @config_manager.add_or_update_sandbox_plugin_record(sandbox_id, update_payload) # 注意参数顺序
               puts "    - DB record update result (changes > 0?): #{db_op_success}"
               update_successful = true #<--- 关键修改：不再依赖 changes > 0
             else
               # 如果列表未更改 (可能因为 reject! 没找到匹配项)，则无需更新数据库
               puts "    - Plugin list in memory unchanged, skipping DB update."
               update_successful = true # 视为成功，因为目标状态已达成
             end

             if update_successful
               UI.messagebox("插件 '#{loader_script_name}' 已成功卸载。")
             else
               UI.messagebox("错误：文件已删除，但更新数据库记录失败。")
             end
          else
             # 这个错误理论上不应该发生，除非记录在删除文件和读取之间被外部删除了
             UI.messagebox("严重错误：在更新数据库时找不到插件包记录 #{managed_plugin_id}。")
             puts "  - CRITICAL ERROR: Could not find record #{managed_plugin_id} for DB update after file deletion."
          end
        rescue => db_error
          UI.messagebox("错误：更新数据库时发生异常: #{db_error.message}")
          puts "  - ERROR during DB update: #{db_error.message}\n#{db_error.backtrace.first(3).join("\n")}"
        end # End begin..rescue for DB operations
  
        else
           # 文件删除失败
           UI.messagebox("插件 '#{loader_script_name}' 部分文件无法删除。\n\n无法处理的文件:\n#{failed_paths.map { |p| "- #{File.basename(p)}" }.join("\n")}")
           puts "  - File deletion failed for: #{failed_paths.inspect}"
        end
  
        # --- 刷新 UI ---
        request_uninstallable_items(sandbox_id) # 无论如何都刷新UI
      end

      def set_load_on_startup(box_id, value)
        @config_manager.set_load_on_startup(box_id, value)
      end
      
      # 1. 卸载 RBZ 包中的单个插件 (修复版)
      def uninstall_single_plugin_from_rbz(install_id, loader_script_name)
        # 修正布尔值调用错误
        protected_info = PROTECTED_PLUGINS[loader_script_name]
        if protected_info
          plugins_root = Sketchup.find_support_file('Plugins')
          full_script_path = File.join(plugins_root, loader_script_name)
          extension = Sketchup.extensions.find { |ext| ext.instance_variable_get(:@extension_path) == full_script_path }
          plugin_display_name = (extension && extension.name) ? extension.name : loader_script_name.chomp('.rb')
          
          message = "操作中止：\n\n'#{plugin_display_name}' " + protected_info[:msg]
          UI.messagebox(message)
          return
        end

        references = find_plugin_references(loader_script_name)
        unless references.empty?
          reference_texts = references.map do |ref|
            " [#{ref[:tab_emoji]} #{ref[:tab_name]}] #{ref[:name]}"
          end
          msg = "警告：以下插件集正在使用此插件：\n- #{reference_texts.join("\n- ")}\n\n确定要继续卸载吗？"
          return if UI.messagebox(msg, MB_YESNO) == IDNO
        end

        plugins_root = Sketchup.find_support_file('Plugins')
        enabled_path = File.join(plugins_root, loader_script_name)
        disabled_path = "#{enabled_path}!"
        script_path_on_disk = File.exist?(enabled_path) ? enabled_path : (File.exist?(disabled_path) ? disabled_path : nil)
      
        items_to_delete = []
        folder_path_to_delete = nil
        source_info = "未知来源" # 用于调试
      
        if script_path_on_disk
          items_to_delete << script_path_on_disk # 脚本本身肯定要删
      
          is_enabled = !script_path_on_disk.end_with?('!')
      
          if is_enabled
            # 优先级 1: 尝试从内存中的 Extension 对象获取
            begin
              ext = Sketchup.extensions.find { |e| e.instance_variable_get(:@extension_path) == script_path_on_disk }
              if ext
                core_path = ext.instance_variable_get(:@path)
                if core_path && !core_path.empty?
                  # (这里的逻辑与 build_plugin_entity 类似，用于从 core_path 推断文件夹)
                  require 'pathname'
                  folder_part = nil
                  if Pathname.new(core_path).absolute?
                    if core_path.start_with?(plugins_root)
                      relative_path = core_path[plugins_root.length..-1].gsub(/^[\\\/]/, '')
                      folder_part = relative_path.split(/[\\\/]/).first
                    end
                  else
                    folder_part = core_path.split(/[\\\/]/).first
                  end
                  if folder_part
                    potential_path = File.join(plugins_root, folder_part)
                    if Dir.exist?(potential_path)
                       folder_path_to_delete = potential_path
                       source_info = "内存(Extension)"
                    end
                  end
                end
              end
            rescue => e
              puts "警告：从 Extension 对象获取关联文件夹时出错: #{e.message}"
            end
          else
            # 优先级 2: 插件已禁用，尝试从数据库缓存获取
            begin
              cache = @config_manager.load_cached_plugins_info
              cached_data = cache[loader_script_name.to_sym]
              if cached_data && cached_data[:associated_folder_path] && Dir.exist?(cached_data[:associated_folder_path])
                folder_path_to_delete = cached_data[:associated_folder_path]
                source_info = "数据库缓存(plugin_cache)"
              end
            rescue => e
              puts "警告：从插件缓存获取关联文件夹时出错: #{e.message}"
            end
          end
      
          # 优先级 3: 如果以上方法都未找到，则回退到启发式匹配
          if folder_path_to_delete.nil?
            begin
              # 调用 identify_single_root_plugin 作为最终手段
              entity = identify_single_root_plugin(script_path_on_disk)
              if entity && entity[:associated_folder_path] && Dir.exist?(entity[:associated_folder_path])
                folder_path_to_delete = entity[:associated_folder_path]
                source_info = "文件名启发式匹配"
              end
            rescue => e
              puts "警告：使用启发式匹配查找关联文件夹时出错: #{e.message}"
            end
          end
      
          # 如果找到了有效的文件夹路径，添加到删除列表
          if folder_path_to_delete
            items_to_delete << folder_path_to_delete
            puts "信息：找到关联文件夹 '#{File.basename(folder_path_to_delete)}' (来源: #{source_info})，将尝试一并删除。"
          else
            puts "信息：未找到明确的关联文件夹可供删除。"
          end
        else
          UI.messagebox("错误：在磁盘上找不到插件脚本文件 '#{loader_script_name}'。")
          request_unified_plugin_view # 刷新UI以反映可能的不一致
          return
        end
      
        failed_paths = safely_delete_plugin_items(items_to_delete.compact)
      
        if failed_paths.empty?
          remove_plugin_references_from_all_collections(loader_script_name)
      
          registry = @config_manager.load_install_registry
          entry = registry[install_id.to_sym]
          if entry
            (entry[:tracked_loaders] || []).reject! { |loader| loader[:loader_script_name] == loader_script_name }
            
            if (entry[:tracked_loaders] || []).empty?
              registry.delete(install_id.to_sym)
              puts "信息：插件包 '#{entry[:rbz_name]}' 中的最后一个插件已被卸载，整个安装记录已移除。"
            end
            
            @config_manager.save_install_registry(registry)
          end
      
          # 清理缓存
          disabled_cache = @config_manager.load_cached_plugins_info
          if disabled_cache.delete(loader_script_name.to_sym)
            @config_manager.save_cached_plugins_info(disabled_cache)
          end
      
          UI.messagebox("插件 '#{loader_script_name}' 已成功卸载。")
          request_unified_plugin_view
        else
          error_message = "以下文件/文件夹当前被锁定且无法删除，请重启SketchUp后再试：\n\n" + failed_paths.join("\n")
          UI.messagebox(error_message)
          request_unified_plugin_view
        end
      end

      # 2. 卸载整个 RBZ 插件包 (修复版)
      def uninstall_rbz_package(install_id)
        registry = @config_manager.load_install_registry
        entry = registry[install_id.to_sym]
        return unless entry
      
        # --- 权限和引用检查 ---
        (entry[:tracked_loaders] || []).each do |loader|
          # 修正布尔值调用错误
          if PROTECTED_PLUGINS[loader[:loader_script_name]]
            message = "操作中止：\n\n您尝试卸载的插件包 '#{entry[:rbz_name]}' 中，包含了受保护的插件 '#{loader[:name]}'"
            UI.messagebox(message)
            return
          end
        end
        all_references = (entry[:tracked_loaders] || []).flat_map do |loader|
          find_plugin_references(loader[:loader_script_name])
        end.uniq
        unless all_references.empty?
          reference_texts = all_references.map { |ref| " [#{ref[:tab_emoji]} #{ref[:tab_name]}] #{ref[:name]}" }
          msg = "警告：您将卸载插件安装包 '#{entry[:rbz_name]}'。\n以下插件集正在使用其中的插件：\n- #{reference_texts.join("\n- ")}\n\n确定要继续吗？"
          return if UI.messagebox(msg, MB_YESNO) == IDNO
        end
      
        # --- 智能卸载逻辑 ---
        plugins_root = Sketchup.find_support_file('Plugins')
        items_to_delete_names = [] # 只存相对名称
        items_to_keep_names = []   # 只存相对名称
      
        # 1. 遍历包内的所有根文件和文件夹
        # 建立高危/公共文件夹绝对防御黑名单
        dangerous_items = Set.new([
          '.', '..', '', '/', '\\', 
          'fgloader', 'rgloader'
        ])
      
        # 1. 遍历包内的所有根文件和文件夹
        (entry[:root_items] || []).each do |item_name|
          # 命中黑名单则直接跳过，绝不触碰
          safe_name = item_name.to_s.strip.downcase
          if dangerous_items.include?(safe_name)
            puts "青砚集: 触发绝对防御，跳过高危或公共项目 '#{item_name}' 的清理。"
            next
          end

          full_path = File.join(plugins_root, item_name)
          is_script = item_name.match?(/\.(rb|rbs|rbe)$/i)
          is_folder = Dir.exist?(full_path) # 判断是否为文件夹
      
          if is_script
            script_ref_count = @config_manager.get_script_reference_count(item_name, install_id)
            if script_ref_count == 0
              items_to_delete_names << item_name # 脚本未被共享，加入删除列表
            else
              items_to_keep_names << item_name # 脚本被共享，加入保留列表
            end
          elsif is_folder
            folder_ref_count = @config_manager.get_reference_count_for_item(item_name, install_id)
            if folder_ref_count == 0
              items_to_delete_names << item_name # 文件夹未被共享，加入删除列表
            else
              items_to_keep_names << item_name # 文件夹被共享，加入保留列表
            end
          else
            items_to_delete_names << item_name # 其他类型文件直接删
          end
        end
      
        # 3. 准备最终要删除的完整路径列表
        full_paths_to_delete = items_to_delete_names.map do |item_name|
          if item_name.match?(/\.(rb|rbs|rbe)$/i)
            [File.join(plugins_root, item_name), File.join(plugins_root, "#{item_name}!")]
          else
            File.join(plugins_root, item_name)
          end
        end.flatten.compact
      
        # 4. 执行安全删除
        failed_paths = safely_delete_plugin_items(full_paths_to_delete)
      
        if failed_paths.empty?
          # --- 文件删除成功后的清理 ---
          disabled_cache = @config_manager.load_cached_plugins_info
          cache_changed = false
          kept_script_names = items_to_keep_names.select { |n| n.match?(/\.(rb|rbs|rbe)$/i) }.to_set
      
          (entry[:tracked_loaders] || []).each do |loader|
            loader_script_name = loader[:loader_script_name]
      
            if kept_script_names.include?(loader_script_name)
              puts "[INFO] Skipping reference/cache cleanup for shared script: #{loader_script_name}"
            else
              puts "[INFO] Cleaning up references/cache for deleted script: #{loader_script_name}"
              # 清理插件集引用
              remove_plugin_references_from_all_collections(loader_script_name)
              # 清理禁用缓存
              if disabled_cache.delete(loader_script_name.to_sym)
                cache_changed = true
              end
            end
          end
          @config_manager.save_cached_plugins_info(disabled_cache) if cache_changed
      
          # 从注册表中删除当前包的记录
          registry.delete(install_id.to_sym)
          @config_manager.save_install_registry(registry)
      
          # 5. 成功信息反馈
          success_message = "插件包 '#{entry[:rbz_name]}' 已成功卸载。"
          kept_scripts = items_to_keep_names.select { |n| n.match?(/\.(rb|rbs|rbe)$/i) }
          kept_folders = items_to_keep_names.reject { |n| n.match?(/\.(rb|rbs|rbe)$/i) }
          if !kept_scripts.empty?
            success_message += "\n\n注意：以下共享脚本文件因仍被其他插件使用而予以保留：\n- #{kept_scripts.join("\n- ")}"
          end
          if !kept_folders.empty?
            success_message += "\n\n注意：以下共享文件夹因仍被其他插件使用而予以保留：\n- #{kept_folders.join("\n- ")}"
          end
          UI.messagebox(success_message)
      
        else
          # 失败信息反馈
          error_message = "插件包 '#{entry[:rbz_name]}' 部分文件无法删除，可能被锁定，请重启SketchUp后再试。\n\n无法处理的文件/文件夹：\n"
          error_message += failed_paths.map { |p| File.basename(p) }.join("\n")
          UI.messagebox(error_message)
        end
      
        # 6. 刷新UI
        request_unified_plugin_view
      end

      # 3. 卸载孤立插件 (修复版)
      def uninstall_loose_plugin(script_path)
        script_name_with_ext = File.basename(script_path)
        loader_script_name = script_name_with_ext.chomp('!')
        
        # 修正布尔值调用错误
        # 错误代码: if PROTECTED_PLUGINS.key?(loader_script_name)[:msg]
        # 正确代码: 直接获取哈希值，如果存在则进入判断
        protected_info = PROTECTED_PLUGINS[loader_script_name]
        if protected_info
          plugins_root = Sketchup.find_support_file('Plugins')
          full_script_path = File.join(plugins_root, loader_script_name)
          extension = Sketchup.extensions.find { |ext| ext.instance_variable_get(:@extension_path) == full_script_path }
          plugin_display_name = (extension && extension.name) ? extension.name : loader_script_name.chomp('.rb')
          
          # 注意：这里要用 protected_info[:msg]
          message = "'#{plugin_display_name}' " + protected_info[:msg]
          UI.messagebox(message)
          return
        end
        
        references = find_plugin_references(loader_script_name)
        unless references.empty?
          reference_texts = references.map do |ref|
            " [#{ref[:tab_emoji]} #{ref[:tab_name]}] #{ref[:name]}"
          end
          msg = "警告：以下插件集正在使用此插件：\n- #{reference_texts.join("\n- ")}\n\n确定要继续卸载吗？"
          return if UI.messagebox(msg, MB_YESNO) == IDNO
        end
        
        items_to_delete = []
        folder_path_to_delete = nil
        source_info = "未知来源"
      
        if script_path && File.exist?(script_path) # 检查脚本路径有效性
          items_to_delete << script_path
      
          is_enabled = !script_path.end_with?('!')
          plugins_root = File.dirname(script_path) # 孤立插件的根目录就是 Plugins
      
          if is_enabled
            # 优先级 1: 尝试从内存中的 Extension 对象获取
            begin
              ext = Sketchup.extensions.find { |e| e.instance_variable_get(:@extension_path) == script_path }
              if ext
                core_path = ext.instance_variable_get(:@path)
                if core_path && !core_path.empty?
                  require 'pathname'
                  folder_part = nil
                  if Pathname.new(core_path).absolute?
                    if core_path.start_with?(plugins_root)
                      relative_path = core_path[plugins_root.length..-1].gsub(/^[\\\/]/, '')
                      folder_part = relative_path.split(/[\\\/]/).first
                    end
                  else
                    folder_part = core_path.split(/[\\\/]/).first
                  end
                  if folder_part
                    potential_path = File.join(plugins_root, folder_part)
                    if Dir.exist?(potential_path)
                       folder_path_to_delete = potential_path
                       source_info = "内存(Extension)"
                    end
                  end
                end
              end
            rescue => e
              puts "警告：从 Extension 对象获取关联文件夹时出错: #{e.message}"
            end
          else
            # 优先级 2: 插件已禁用，尝试从数据库缓存获取
            begin
              cache = @config_manager.load_cached_plugins_info
              cached_data = cache[loader_script_name.to_sym]
              if cached_data && cached_data[:associated_folder_path] && Dir.exist?(cached_data[:associated_folder_path])
                folder_path_to_delete = cached_data[:associated_folder_path]
                source_info = "数据库缓存(plugin_cache)"
              end
            rescue => e
              puts "警告：从插件缓存获取关联文件夹时出错: #{e.message}"
            end
          end
      
          # 拒绝删除公共或系统级的关联文件夹
          if folder_path_to_delete
            safe_folder_name = File.basename(folder_path_to_delete).strip.downcase
            if ['fgloader', 'rgloader'].include?(safe_folder_name)
              puts "信息：触发防御机制，拒绝关联删除公共文件夹 '#{File.basename(folder_path_to_delete)}'。"
              folder_path_to_delete = nil
            end
          end

          # 如果找到了有效的文件夹路径，添加到删除列表
          if folder_path_to_delete
            items_to_delete << folder_path_to_delete
            puts "信息：找到关联文件夹 '#{File.basename(folder_path_to_delete)}' (来源: #{source_info})，将尝试一并删除。"
          else
            puts "信息：未找到明确的关联文件夹可供删除。"
          end
      
          if folder_path_to_delete
            items_to_delete << folder_path_to_delete
            puts "信息：找到关联文件夹 '#{File.basename(folder_path_to_delete)}' (来源: #{source_info})，将尝试一并删除。"
          else
             puts "信息：未找到明确的关联文件夹可供删除。"
          end
        else
          UI.messagebox("错误：在磁盘上找不到插件脚本文件 '#{script_name_with_ext}'。")
          request_unified_plugin_view
          return
        end
      
        failed_paths = safely_delete_plugin_items(items_to_delete.compact)
      
        if failed_paths.empty?
          remove_plugin_references_from_all_collections(loader_script_name)
          # 无论该插件之前是启用还是禁用，只要卸载了，就必须清除 plugin_cache
          cache = @config_manager.load_cached_plugins_info
          if cache.delete(loader_script_name.to_sym)
            @config_manager.save_cached_plugins_info(cache)
            puts "青砚集: 卸载 Loose 插件，已清除对应的 plugin_cache。"
          end
          UI.messagebox("其他渠道插件 '#{script_name_with_ext}' 已成功卸载。")
          request_unified_plugin_view
        else
          error_message = "以下文件/文件夹当前被锁定且无法删除，请重启SketchUp后再试：\n\n" + failed_paths.join("\n")
          UI.messagebox(error_message)
          request_unified_plugin_view
        end
      end

      def remove_reference_from_collection(collection_id, shortcut_id)
        # 1. 直接操作数据库查找要删除的快捷方式
        db = @config_manager.instance_variable_get(:@db)
        shortcut_to_remove = db.get_first_row("SELECT * FROM shortcuts WHERE id = ?", shortcut_id)
        return unless shortcut_to_remove
        
        # 2. 从数据库中移除快捷方式
        @config_manager.remove_shortcut(shortcut_id)
        
        # 移除工具栏清理逻辑
        # 旧逻辑：@config_manager.remove_toolbars_from_box_order(collection_id, toolbars_to_remove)
        # 新逻辑：保留工具栏配置。
        # 这样用户清理掉“过时”的快捷方式引用后，工具栏依然保留在工具集中，
        # 并可以通过我们新的“自动反查加载”机制继续正常工作。
        
        # 3. 刷新界面
        request_collection_details(collection_id)
      end
      
      def resize_main_dialog(width_change)
        @dialog_manager.resize(width_change)
      end

      # [V3.0 - 混合搜索模式]
      def perform_deep_search(search_term)
        return if search_term.nil? || search_term.strip.empty?
        term = search_term.strip.downcase

        direct_hits = []
        matching_box_ids = Set.new
        added_fingerprints = Set.new
        
        # --- 数据准备：从数据库和内存中获取所有需要的数据 ---
        all_boxes_from_db = @config_manager.instance_variable_get(:@db).execute("SELECT id, name, toolbar_order FROM boxes")
        all_shortcuts_from_db = @config_manager.instance_variable_get(:@db).execute("SELECT box_id, display_info FROM shortcuts")
        all_boxes_cache = @config_manager.get_display_data[:boxes]

        # ============================================================================
        # 阶段一：直接命中 (内存闪电搜索，用于快速查找已加载的图标)
        # ============================================================================
        begin
          # 创建一个从工具栏名称到 Box ID 的映射表，以便快速查找归属
          toolbar_to_box_map = {}
          all_boxes_from_db.each do |box|
            toolbar_names = JSON.parse(box['toolbar_order']) rescue []
            toolbar_names.each do |toolbar_name|
              toolbar_to_box_map[toolbar_name] = box['id']
            end
          end
          
          ObjectSpace.each_object(UI::Toolbar) do |toolbar|
            next unless toolbar_to_box_map.key?(toolbar.name) # 只搜索属于我们管理范围的工具栏
            
            box_id = toolbar_to_box_map[toolbar.name]
            box_info = all_boxes_cache[box_id.to_sym]
            
            toolbar.each_with_index do |command, index|
              next unless command.is_a?(UI::Command)
              tooltip = command.tooltip
              next if tooltip.nil? || tooltip.empty?

              # 执行拼音和文本匹配
              is_match = tooltip.downcase.include?(term) ||
                         HanziToPinyin.hanzi_to_pinyin(sanitize_for_pinyin(tooltip)).downcase.include?(term) ||
                         HanziToPinyin.hanzi_2_py(sanitize_for_pinyin(tooltip)).gsub(/\s/, '').downcase.include?(term)
              
              if is_match
                # 添加指纹去重
                # 1. 计算当前命令的指纹
                fingerprint = [
                  @toolbar_sandbox.send(:_sanitize_string, command.menu_text), # 使用 ToolbarSandbox 的私有方法
                  @toolbar_sandbox.send(:_sanitize_string, command.tooltip),
                  @toolbar_sandbox.send(:_sanitize_string, command.status_bar_text)
                ]
    
                # 2. 检查指纹是否已添加过
                next if added_fingerprints.include?(fingerprint) # 如果已存在，跳过此命令
    
                # 3. 如果是新的指纹，将其添加到 Set 中
                added_fingerprints.add(fingerprint)
                tooltip_for_id = tooltip.empty? ? "NoTooltip_#{command.object_id}" : tooltip
                
                # 同步使用新的 ::: 分隔符，以便搜索结果也能匹配到正确的 ID
                unique_id = "#{toolbar.name}:::#{index}:::#{tooltip_for_id}"
                
                # 加载自定义名称表（这里为了性能可以提到循环外面，但写在这里最简单直观）
                custom_tooltips = @config_manager.load_custom_tooltips
                display_tooltip = custom_tooltips[unique_id] || tooltip

                @captured_command_cache[unique_id] ||= { command: command }

                direct_hits << {
                  iconTooltip: display_tooltip, # 使用覆盖后的名称
                  iconDataUri: @toolbar_sandbox.get_icon_data_uri(command),
                  commandId: unique_id,
                  boxName: box_info ? box_info[:name] : '未知工具集',
                  boxId: box_id
                }
              end
            end
          end
        rescue => e
          puts "Error during in-memory direct search: #{e.message}"
        end

        # ============================================================================
        # 阶段二：关联结果 (数据库全面搜索，用于查找所有相关的工具集/插件包)
        # ============================================================================
        # 搜索 A: 匹配 Box 名称
        all_boxes_from_db.each do |box|
          box_name = box['name'] || ''
          if box_name.downcase.include?(term) || HanziToPinyin.hanzi_to_pinyin(sanitize_for_pinyin(box_name)).downcase.include?(term) || HanziToPinyin.hanzi_2_py(sanitize_for_pinyin(box_name)).gsub(/\s/, '').downcase.include?(term)
            matching_box_ids.add(box['id'])
          end
        end

        # 搜索 B: 匹配工具栏名称
        all_boxes_from_db.each do |box|
          next unless box['toolbar_order']
          toolbar_names = JSON.parse(box['toolbar_order']) rescue []
          toolbar_names.each do |name|
            if name.downcase.include?(term) || HanziToPinyin.hanzi_to_pinyin(sanitize_for_pinyin(name)).downcase.include?(term) || HanziToPinyin.hanzi_2_py(sanitize_for_pinyin(name)).gsub(/\s/, '').downcase.include?(term)
              matching_box_ids.add(box['id']); break
            end
          end
        end
        
        # 搜索 C: 匹配插件名称
        all_shortcuts_from_db.each do |shortcut|
          display_info = JSON.parse(shortcut['display_info'], symbolize_names: true) rescue {}
          plugin_names = []
          plugin_names << display_info[:name] if display_info[:name]
          (display_info[:contained_plugins] || []).each { |p| plugin_names << p[:name] if p[:name] }
          plugin_names.compact.uniq.each do |name|
            if name.downcase.include?(term) || HanziToPinyin.hanzi_to_pinyin(sanitize_for_pinyin(name)).downcase.include?(term) || HanziToPinyin.hanzi_2_py(sanitize_for_pinyin(name)).gsub(/\s/, '').downcase.include?(term)
              matching_box_ids.add(shortcut['box_id']); break
            end
          end
        end
        
        # --- 结果整合 ---
        indirect_hits = matching_box_ids.map { |id| all_boxes_cache[id.to_sym] }.compact
        
        final_results = {
          directHits: direct_hits,
          indirectHits: indirect_hits
        }
        
        @dialog_manager.call_js('app.displayDeepSearchResults', final_results)
      end

      # 响应前端请求，扫描并返回根目录插件列表
      def request_root_plugins
        # 使用计时器异步执行，防止UI卡顿
        UI.start_timer(0.1, false) do
          entities = identify_root_plugins
          @uninstaller_dialog.call_js('app.displayRootPlugins', entities)
        end
      end

      # V5.1: 全量快照模式 - 修复路径兼容性与 UI 开关状态同步问题
      def toggle_root_plugin_enabled(script_path, is_enabling, suppress_prompt: false)
        return unless script_path && !script_path.empty?
        
        # 路径合法性检查
        if !script_path.include?('/') && !script_path.include?('\\') && script_path.length > 30
          puts "青砚集: 错误 - toggle_root_plugin_enabled 接收到了无效路径: #{script_path}"
          return
        end
      
        original_basename = File.basename(script_path, '!')
        dir = File.dirname(script_path)
        source_path = is_enabling ? File.join(dir, "#{original_basename}!") : File.join(dir, original_basename)
        destination_path = is_enabling ? File.join(dir, original_basename) : File.join(dir, "#{original_basename}!")
      
        # 保护逻辑
        if PROTECTED_PLUGINS.key?(original_basename) && !is_enabling
          protected_info = PROTECTED_PLUGINS[original_basename]
          extension = Sketchup.extensions.find { |ext| ext.instance_variable_get(:@extension_path) == source_path }
          plugin_display_name = (extension && extension.name) ? extension.name : original_basename.chomp('.rb')
          message = "操作中止：\n\n'#{plugin_display_name}' #{protected_info[:msg]}"
          UI.messagebox(message)
          return
        end
      
        # 启用时的引用警告（供独立使用时参考）
        if is_enabling && !suppress_prompt
           references = find_plugin_references(original_basename)
           unless references.empty?
             reference_texts = references.map do |ref|
               " [#{ref[:tab_emoji]} #{ref[:tab_name]}] #{ref[:name]}"
             end
             msg = "提示：此插件目前被以下插件集引用：\n- #{reference_texts.join("\n- ")}\n\n启用后，它将常驻在 SketchUp 中。\n确定要启用它吗？"
             return if UI.messagebox(msg, MB_YESNO) == IDNO
           end
        end
      
        # --- 禁用逻辑：轻量级快照比对 ---
        if !is_enabling
          source_entity = identify_single_root_plugin(source_path) 
          cache = @config_manager.load_cached_plugins_info
          original_sym = original_basename.to_sym
          cached_data = cache[original_sym]
          
          # 1. 特征指纹比对 (版本号、名称、作者)
          is_match = false
          if cached_data
            is_match = (cached_data[:version] == source_entity[:version] && 
                        cached_data[:name] == source_entity[:name] && 
                        cached_data[:author] == source_entity[:author])
          end

          if is_match
            puts "青砚集: 禁用插件 '#{original_basename}'，特征指纹一致，保留现有全量原子快照。"
          else
            puts "青砚集: 禁用插件 '#{original_basename}'，特征指纹不匹配或无缓存，生成新快照..."
            
            # 2. 收集底稿名册 (不再区分 Tracked 或 Loose，统一兼并)
            known_toolbars = []
            existing_icon = nil
            saved_menu_commands = [] 
            
            # 兜底查询死数据表 tracked_plugins (防漏机制)
            if @config_manager.is_plugin_tracked?(original_basename)
              tracked_info = @config_manager.get_tracked_plugin_info_by_script(original_basename)
              if tracked_info
                known_toolbars = tracked_info[:toolbars] || []
                existing_icon = tracked_info[:icon]
                saved_menu_commands = tracked_info[:menu_commands] || []
              end
            end
            
            # 合并当前缓存里的底稿
            if cached_data
              known_toolbars = (cached_data[:toolbars] || []).empty? ? known_toolbars : cached_data[:toolbars]
              existing_icon ||= cached_data[:icon]
              saved_menu_commands += Array(cached_data[:menu_commands])
            end
            saved_menu_commands.uniq!
      
            # 3. 实时捕获最新的原子化工具栏数据 (toolbars_atomic)
            toolbars_atomic_map = {}
            if known_toolbars && !known_toolbars.empty?
              captured_data, _ = @toolbar_sandbox.capture_existing_toolbars_by_name(known_toolbars, {})
              captured_data.each do |tb_data|
                tb_name = tb_data[:name]
                toolbars_atomic_map[tb_name] ||= { "name" => tb_name, "icons" => [] }
                
                (tb_data[:icons] || []).each do |icon_data|
                  toolbars_atomic_map[tb_name]["icons"] << {
                    "unique_id" => icon_data[:unique_id],
                    "tooltip" => icon_data[:tooltip],
                    "icon_data_uri" => icon_data[:icon_data_uri]
                  }
                end
              end
              
              # 兜底主图标
              if existing_icon.nil? && !captured_data.empty?
                first_tb = captured_data.first
                valid_icon = (first_tb[:icons] || []).find { |i| i[:icon_data_uri] && i[:icon_data_uri].start_with?("data:image") }
                existing_icon = valid_icon[:icon_data_uri] if valid_icon
              end
            end
      
            # 4. 封装全量数据包并存入缓存
            new_data = {
              name: source_entity[:name], 
              author: source_entity[:author], 
              version: source_entity[:version],
              description: source_entity[:description], 
              loader_script_name: source_entity[:loader_script_name],
              associated_folder: source_entity[:associated_folder], 
              # 修复 1：移除 absolute path，保证跨电脑迁移数据的安全
              toolbars: known_toolbars,
              toolbars_atomic: toolbars_atomic_map.values,
              icon: existing_icon,
              menu_commands: saved_menu_commands
            }.compact
            
            cache[original_sym] = new_data
            @config_manager.save_cached_plugins_info(cache)
          end
        end
      
        # --- 执行文件重命名（保证同插件仅存在唯一引导文件） ---
        begin
          if File.exist?(destination_path)
            if !is_enabling
              # 禁用态且同时存在 .rb 与 .rb!：删除旧 .rb!，并将新 .rb 重命名为 .rb!
              FileUtils.rm_f(destination_path)
              File.rename(source_path, destination_path)
            else
              # 启用态且目标 .rb 已存在：删除冗余旧 .rb!，保留现有新 .rb
              FileUtils.rm_f(source_path)
            end
          else
            File.rename(source_path, destination_path)
          end
        rescue => e
          UI.messagebox("文件操作失败: #{e.message}")
          return
        end
      
        # --- 启用逻辑：分流与加载 ---
        if is_enabling
          remove_shortcut_references_only(original_basename)
          
          # 核心：永远不清理 plugin_cache，全量快照留在数据库里供 UI 秒开
          begin
            require_with_dependency_support(destination_path, original_basename)
          rescue => e
            UI.messagebox("插件 '#{original_basename}' 加载失败: #{e.message}")
          end
        end
        
        # 获取最新的状态数据
        updated_references = find_plugin_references(original_basename)
        
        # 实时嗅探真实的内存加载状态
        is_live_now = _is_plugin_loaded_in_memory?(original_basename)
        
        if @uninstaller_dialog&.is_visible?
          # 1. 更新文件启用/禁用开关状态 (使用 is_enabling)
          @uninstaller_dialog.call_js('app.updateSinglePluginState', original_basename, destination_path, is_enabling, updated_references)
          
          # 2. 同步更新内存加载指示器状态
          @uninstaller_dialog.call_js('app.updatePluginMemoryStatus', original_basename, is_live_now)
        end
      end

      # 在文件浏览器中定位插件
      def locate_root_plugin(paths)
        return unless paths.is_a?(Array) && !paths.empty?
        # 只打开第一个路径所在的文件夹
        target_path = paths.first
        UI.openURL("file:///#{File.dirname(target_path)}")
      end

      # 新增：将一个已安装在工具箱的插件转移到根目录
      def move_managed_plugin_to_root(box_id, install_id)
        # 1. 获取所需信息
        plugins_root = Sketchup.find_support_file('Plugins')
        box_manifest = @config_manager.load_box_manifest(box_id)
        plugin_entry = (box_manifest[:plugins] || []).find { |p| p[:id] == install_id }
        
        return unless plugin_entry && plugin_entry[:root_items]

        # --- V V 新增：初步确认对话框 V V ---
        plugin_name = plugin_entry.dig(:extension_info, :name) || plugin_entry[:rbz_name] || "选定的插件"
        
        initial_confirmation_message = "您确定要将插件 '#{plugin_name}' 从工具箱转移到SketchUp的Plugins根目录吗？\n\n此操作建议用于解决插件在工具箱中无法正常工作的问题。"
        
        result = UI.messagebox(initial_confirmation_message, MB_YESNO)
        return if result == IDNO # 如果用户选择“否”，则中止操作

        # 2. 冲突检测
        conflicts = plugin_entry[:root_items].select { |item| File.exist?(File.join(plugins_root, item)) }

        if !conflicts.empty?
          message = "操作中止：Plugins目录中已存在以下同名文件/文件夹：\n\n"
          message += conflicts.map { |c| "- #{c}" }.join("\n")
          message += "\n\n是否要覆盖这些文件/文件夹？覆盖可能会影响其他插件的正常使用。"
          overwrite_result = UI.messagebox(message, MB_YESNO)
          return if overwrite_result == IDNO
        end

        # 3. 执行转移
        box_path = @config_manager.get_box_path(box_id)
        begin
          plugin_entry[:root_items].each do |item|
            source = File.join(box_path, item)
            destination = File.join(plugins_root, item)
            # 如果目标已存在且是文件夹，先删除，防止合并内容
            FileUtils.rm_rf(destination) if File.directory?(destination) && conflicts.include?(item)
            FileUtils.mv(source, destination) if File.exist?(source)
          end
        rescue => e
          UI.messagebox("转移文件时发生错误: #{e.message}")
          return
        end

        # 4. 更新配置
        @config_manager.remove_plugin_entry(box_id, install_id)
        
        # 5. 反馈与刷新
        UI.messagebox("插件已成功转移到Plugins根目录。\n\n建议重启SketchUp以确保插件被正确加载。")
        # 刷新两个视图
        request_uninstallable_items(box_id)
        request_root_plugins
      end

      def open_plugins_root_folder
        plugins_root = Sketchup.find_support_file('Plugins')
        open_folder_in_explorer(plugins_root)
      end

      # 新增：将所有非系统插件加入检测队列
      def schedule_all_plugins_for_detection
        plugins_root = Sketchup.find_support_file('Plugins')
        return unless plugins_root && Dir.exist?(plugins_root)
        
        all_scripts = Dir.glob(File.join(plugins_root, "*.{rb,rb!,rbs,rbs!,rbe,rbe!}"))
        
        # 这里的过滤只是初步筛选，schedule_plugins_for_detection 内部还有更严格的过滤
        if all_scripts.empty?
          UI.messagebox("Plugins 目录下没有找到任何插件。")
          return
        end
        
        result = UI.messagebox("这将把所有已安装的插件加入检测队列, 用于更新其元数据.\n将在下次启动 SketchUp 时进行检测.\n\n确定要继续吗? ", MB_YESNO)
        if result == IDYES
           schedule_plugins_for_detection(all_scripts, mode: 'normal')
        end
      end

      # 新增：将所有插件加入“加载测试”队列
      def schedule_load_test
        plugins_root = Sketchup.find_support_file('Plugins')
        return unless plugins_root && Dir.exist?(plugins_root)
        
        all_scripts = Dir.glob(File.join(plugins_root, "*.{rb,rb!,rbs,rbs!,rbe,rbe!}"))
        
        if all_scripts.empty?
          UI.messagebox("没有插件可供测试。")
          return
        end
        
        msg = "[ 插件加载测试 ]\n\n" \
              "此功能将在下次启动时尝试加载所有插件, 以排查导致 SketchUp 闪退/崩溃的原因.\n\n" \
              "注意:\n" \
              "1. 仅执行加载测试, 不会修改任何插件数据.\n" \
              "2. 如果遇到闪退/崩溃, 再次启动 SketchUp 即可看到错误报告.\n\n" \
              "是否继续?"
              
        result = UI.messagebox(msg, MB_YESNO)
        if result == IDYES
           schedule_plugins_for_detection(all_scripts, mode: 'test')
        end
      end

      # --- 新增：打开指定插件包的文件夹 ---
      def open_sandbox_folder(box_id)
        return unless box_id
        box_path = @config_manager.get_box_path(box_id) #
        if box_path && Dir.exist?(box_path)
          open_folder_in_explorer(box_path) #
        else
          UI.messagebox("错误：找不到插件包 '#{box_id}' 的文件夹路径。")
        end
      end

      def move_root_plugin_to_box(script_path, destination_box_id)
        # 1. 获取插件的完整信息
        plugin_entity = identify_single_root_plugin(script_path)
        return unless plugin_entity && !plugin_entity.empty?
    
        destination_box_path = @config_manager.get_box_path(destination_box_id)
        return unless Dir.exist?(destination_box_path)
        
        # 2. 初步确认
        plugin_name = plugin_entity[:name] || plugin_entity[:loader_script_name]
        initial_confirmation_message = "您确定要将插件 '#{plugin_name}' 从工具箱转移到SketchUp的Plugins根目录吗？\n\n此操作建议用于解决插件在工具箱中无法正常工作的问题。"
        result = UI.messagebox(initial_confirmation_message, MB_YESNO)
        return if result == IDNO
        
        # 3. 冲突检测
        items_to_move = [plugin_entity[:loader_script_name]]
        items_to_move << plugin_entity[:associated_folder] if plugin_entity[:associated_folder]
        
        conflicts = items_to_move.compact.select do |item|
          File.exist?(File.join(destination_box_path, item))
        end
    
        unless conflicts.empty?
          message = "操作中止：目标工具箱中已存在以下同名文件/文件夹：\n\n"
          message += conflicts.map { |c| "- #{c}" }.join("\n") + "\n\n是否要覆盖？"
          overwrite_result = UI.messagebox(message, MB_YESNO)
          return if overwrite_result == IDNO
        end
    
        # 4. 执行移动
        begin
          # 移动引导脚本
          source_script = plugin_entity[:script_path]
          dest_script = File.join(destination_box_path, plugin_entity[:loader_script_name])
          FileUtils.mv(source_script, dest_script) if File.exist?(source_script)
          
          # 移动关联文件夹
          if plugin_entity[:associated_folder_path] && Dir.exist?(plugin_entity[:associated_folder_path])
            source_folder = plugin_entity[:associated_folder_path]
            dest_folder = File.join(destination_box_path, plugin_entity[:associated_folder])
            FileUtils.rm_rf(dest_folder) if Dir.exist?(dest_folder)
            FileUtils.mv(source_folder, dest_folder)
          end
        rescue => e
          UI.messagebox("转移文件时发生错误: #{e.message}")
          return
        end
    
        # 5. 更新目标工具箱的 manifest.json
        extension_data = {
          name: plugin_entity[:name],
          creator: plugin_entity[:author],
          version: plugin_entity[:version],
          description: ""
        }
        @config_manager.promote_loose_plugin(destination_box_id, dest_script, extension_data)
        
        # 6. 清理缓存
        cache = @config_manager.load_cached_plugins_info
        if cache.delete(plugin_entity[:loader_script_name].to_sym)
          @config_manager.save_cached_plugins_info(cache)
        end
        
        # 7. 刷新UI
        UI.messagebox("插件 '#{plugin_entity[:name]}' 已成功转移。")
        request_root_plugins
        request_uninstallable_items(destination_box_id)
      end
        
      def move_loose_plugin_to_root(box_id, script_path)
        return unless box_id && script_path && File.exist?(script_path)

        # --- 核心修正：使用一套独立的、为此功能专门优化的识别逻辑 ---
        
        # 1. 初始化，准备基础信息
        box_path = @config_manager.get_box_path(box_id)
        script_name = File.basename(script_path)
        basename_no_ext = File.basename(script_path, '.*').chomp('!')
        associated_folder = nil
        associated_folder_path = nil

        # 2. 尝试从已加载的插件中获取精确信息 (如果工具箱已加载)
        ext = Sketchup.extensions.find { |e| e.instance_variable_get(:@extension_path) == script_path }
        
        if ext
          # 如果插件已加载，我们可以尝试用更精确的方式推断文件夹
          core_path = ext.instance_variable_get(:@path)
          if core_path && !core_path.empty?
            require 'pathname'
            pn = Pathname.new(core_path)
            folder_part = pn.absolute? ? nil : core_path.split(/[\\\/]/).first # 只处理相对路径
            associated_folder = box_path ? Dir.entries(box_path).find { |f| f.casecmp(folder_part) == 0 if folder_part } : nil
          end
        end

        # 3. 如果上面没找到，或者插件未加载，则使用我们最可靠的文件名启发式匹配
        if associated_folder.nil?
          associated_folder = Dir.entries(box_path).find { |f| File.directory?(File.join(box_path, f)) && f.casecmp(basename_no_ext) == 0 }
          associated_folder ||= Dir.entries(box_path).find { |f| File.directory?(File.join(box_path, f)) && f.casecmp(basename_no_ext.gsub(/^[!_~]/, '')) == 0 }
        end
        
        # 4. 如果找到了文件夹，则确定其完整路径
        associated_folder_path = File.join(box_path, associated_folder) if associated_folder

        # --- 识别逻辑结束 ---

        # 5. 初步确认
        plugin_name = ext ? ext.name : basename_no_ext
        result = UI.messagebox("您确定要将散装插件 '#{plugin_name}' 从工具箱转移到SketchUp的Plugins根目录吗？", MB_YESNO)
        return if result == IDNO

        # 6. 冲突检测
        plugins_root = Sketchup.find_support_file('Plugins')
        items_to_move_names = [script_name]
        items_to_move_names << associated_folder if associated_folder
        
        conflicts = items_to_move_names.compact.select { |item| File.exist?(File.join(plugins_root, item)) }
        if !conflicts.empty?
          message = "操作中止：Plugins目录中已存在同名文件/文件夹：\n\n" + conflicts.join("\n") + "\n\n是否要覆盖？"
          overwrite_result = UI.messagebox(message, MB_YESNO)
          return if overwrite_result == IDNO
        end

        # 7. 执行转移
        begin
          destination_script = File.join(plugins_root, script_name)
          FileUtils.mv(script_path, destination_script)
          
          if associated_folder_path && Dir.exist?(associated_folder_path)
            destination_folder = File.join(plugins_root, associated_folder)
            FileUtils.rm_rf(destination_folder) if Dir.exist?(destination_folder)
            FileUtils.mv(associated_folder_path, destination_folder)
          end
        rescue => e
          UI.messagebox("转移文件时发生错误: #{e.message}")
          return
        end

        # 8. 更新原工具箱的 manifest.json
        @config_manager.remove_plugin_entry_by_script_name(box_id, script_name)
        
        # 9. 反馈与刷新
        UI.messagebox("插件已成功转移。")
        request_uninstallable_items(box_id)
        request_root_plugins
      end

      # 新增：内存嗅探辅助方法
      def _is_plugin_loaded_in_memory?(loader_script_name)
        return false if loader_script_name.nil? || loader_script_name.empty?
        # 清除可能存在的禁用后缀
        clean_name = loader_script_name.chomp('!')
        
        # 1. 检查已实例化的 SketchupExtension
        if Sketchup.extensions.any? { |ext| File.basename(ext.instance_variable_get(:@extension_path).to_s).casecmp?(clean_name) && ext.loaded? }
          return true
        end
        
        # 2. 检查底层 Ruby 虚拟机的已加载特征
        if $LOADED_FEATURES.any? { |path| File.basename(path).casecmp?(clean_name) }
          return true
        end
        
        false
      end

      # [V9.2 - 优化依赖显示为插件名]
      def request_unified_plugin_view
        @config_manager.verify_and_cleanup_plugin_records!
        @config_manager.reconcile_install_registry!
      
        # --- 步骤 1: 准备所有数据源 ---
        plugins_root = Sketchup.find_support_file('Plugins')
        all_live_plugins = identify_root_plugins 
        disabled_cache = @config_manager.load_cached_plugins_info 
        registry = @config_manager.load_install_registry 
        db = @config_manager.instance_variable_get(:@db)
        
        # 提取待检测队列状态映射
        pending_list = @config_manager.get_pending_detection_list || []
        pending_map = {}
        pending_list.each do |item|
          if item.is_a?(Hash) && item['name']
            clean_name = item['name'].chomp('!') # 剥离 ! 以便与 script_name 匹配
            pending_map[clean_name] = item['state']
          end
        end
        
        # 获取全局依赖映射表
        dependencies_map = @config_manager.get_custom_plugin_dependencies

        # 构建实时工具栏图标映射表
        # 结构: { "ToolbarName" => { name: "...", icons: [...] } }
        live_toolbars_list = @toolbar_sandbox.get_all_toolbars_with_icons
        live_toolbars_map = live_toolbars_list.each_with_object({}) do |tb, map|
          map[tb[:name].to_s] = tb
        end
        
        # 构建一个全局的“脚本名 -> 插件名”查找表
        # 我们利用现有的数据源来构建这个表，不需要额外的IO操作
        script_to_name_map = {}
        
        # 1. 从缓存中获取名称
        disabled_cache.each do |script_sym, info|
          name = info[:name]
          script_to_name_map[script_sym.to_s] = name if name && !name.empty?
        end
        
        # 2. 从实时扫描中获取名称 (优先级更高)
        all_live_plugins.each do |entity|
          name = entity[:name]
          loader = entity[:loader_script_name]
          script_to_name_map[loader] = name if loader && name && !name.empty?
        end
      
        # --- 步骤 2: 构建脚本到“本体”信息的映射 ---
        main_entry_map = {}
      
        # 2a. 优先处理 RBZ 追踪的插件
        tracked_plugins_info = {}
        db.execute("SELECT install_id, loader_script_name FROM tracked_plugins").each do |row|
          script_name = row['loader_script_name']
          install_id = row['install_id']
          tracked_plugins_info[script_name] = install_id
        end
      
        # 全面统计未探测的“黑户插件” (无视启用/禁用状态，默默抓取)
        untracked_scripts = []
        all_scripts_on_disk = Dir.glob(File.join(plugins_root, "*.{rb,rbs,rbe,rb!,rbs!,rbe!}"))
        
        all_scripts_on_disk.each do |script_path|
          filename = File.basename(script_path)
          clean_name = filename.chomp('!')
          basename_no_ext = File.basename(clean_name, '.*')
          
          # 1. 安全过滤：排除青砚集核心组件与受保护的系统插件
          next if clean_name == 'InkStone_Manager.rb' || clean_name == '!_ink_start_helper.rb'
          next if PROTECTED_PLUGINS.key?(clean_name) || PROTECTED_PLUGINS.key?("#{basename_no_ext}.rb")
          
          # 2. 身份排查：查族谱
          is_tracked = tracked_plugins_info.key?(clean_name)
          is_cached = disabled_cache.key?(clean_name.to_sym)
          is_pending = pending_map.key?(clean_name)
          
          # 3. 如果既没有安装记录，也没有缓存快照，还没在待检测队列中排队
          if !is_tracked && !is_cached && !is_pending
            # 直接把物理路径塞进名单发给前端穿梭框，绝不触发 require 污染内存！
            untracked_scripts << script_path
          end
        end
      
        # 2b. 遍历所有磁盘上的插件实体
        all_live_plugins.each do |live_entity|
          script_name = live_entity[:loader_script_name]
          next unless script_name
      
          install_id = tracked_plugins_info[script_name]
      
          if install_id
            rbz_entry = registry[install_id.to_sym]
            main_entry_map[script_name] = {
              type: 'rbz',
              owner_id: install_id.to_s,
              owner_name: rbz_entry ? rbz_entry[:rbz_name] : '未知 RBZ 包',
              is_enabled: live_entity[:is_enabled],
              script_path: live_entity[:script_path]
            }
          elsif PROTECTED_PLUGINS.key?(script_name)
            main_entry_map[script_name] = {
              type: 'system',
              owner_id: nil,
              owner_name: '系统插件',
              is_enabled: live_entity[:is_enabled],
              script_path: live_entity[:script_path]
            }
          else
            main_entry_map[script_name] = {
              type: 'loose',
              owner_id: nil,
              owner_name: '其他渠道插件',
              is_enabled: live_entity[:is_enabled],
              script_path: live_entity[:script_path]
            }
          end
        end
      
        # --- 步骤 3: 初始化结果容器 ---
        local_packages = []
        loose_plugins = []
        system_plugins = []

        # 定义提取富工具栏数据的 Lambda
        build_rich_toolbars = lambda do |script_name, toolbar_names_list|
          return [] unless toolbar_names_list && !toolbar_names_list.empty?
          
          cached_info = disabled_cache[script_name.to_sym] || {}
          toolbars_atomic = cached_info[:toolbars_atomic] || []
          cached_previews = cached_info[:toolbar_previews] ? cached_info[:toolbar_previews].transform_keys(&:to_s) : {}

          toolbar_names_list.map do |tb_name|
            tb_name_str = tb_name.to_s
            icons_array = []

            # 优先级 A: 内存实时数据
            if live_toolbars_map.key?(tb_name_str)
              # 提取 icon_data_uri 字符串适配管理界面的前端格式
              raw_icons = live_toolbars_map[tb_name_str][:icons] || []
              icons_array = raw_icons.map { |i| i[:icon_data_uri] || i["icon_data_uri"] }
              
            # 优先级 B: 全新原子化快照
            elsif !toolbars_atomic.empty?
              atomic_tb = toolbars_atomic.find { |t| t[:name] == tb_name_str || t["name"] == tb_name_str }
              if atomic_tb
                raw_icons = atomic_tb[:icons] || atomic_tb["icons"] || []
                # 提取 icon_data_uri 字符串适配管理界面的前端格式
                icons_array = raw_icons.map { |i| i[:icon_data_uri] || i["icon_data_uri"] }
              end
              
            # 优先级 C: 兼容旧版本 previews 字段
            elsif cached_previews.key?(tb_name_str)
              icons_array = cached_previews[tb_name_str] || []
            end
            
            {
              name: tb_name_str,
              icons: icons_array.compact.take(10) # 保留最多10个用于管理器概览显示
            }
          end
        end
      
        # --- 步骤 4: 处理 RBZ 安装包 ---
        registry.each do |install_id_sym, entry|
          install_id = install_id_sym.to_s
          package_data = {
            id: install_id,
            rbz_name: entry[:rbz_name],
            installed_at: entry[:installed_at],
            plugins: [],
            name: entry[:name],
            description_short: entry[:description_short],
            icon_base64: entry[:icon_base64]
          }
      
          # 遍历 root_items
          (entry[:root_items] || []).each do |item_name|
            next unless item_name.match?(/\.(rb|rbs|rbe)$/i)
            script_name = item_name
            next unless main_entry_map.key?(script_name)

            cached_info = disabled_cache[script_name.to_sym] || {}
      
            main_entry_details = main_entry_map[script_name]
            is_main_entry_here = (main_entry_details[:type] == 'rbz' && main_entry_details[:owner_id] == install_id)
      
            live_entity = all_live_plugins.find { |p| p[:loader_script_name] == script_name }
            metadata = {}
            if live_entity && live_entity[:is_enabled]
              # 补回被丢失的缓存富文本数据
              metadata = live_entity.dup
              metadata[:toolbars] = cached_info[:toolbars] || cached_info[:captured_toolbars] || []
              metadata[:menu_commands] = cached_info[:menu_commands] || []
              metadata[:icon] = cached_info[:icon] || cached_info["icon"]
            else
              metadata = cached_info.dup # 完全继承缓存
              metadata[:loader_script_name] ||= script_name
              metadata[:name] ||= File.basename(script_name, '.*')
              metadata[:is_enabled] = main_entry_details[:is_enabled]
              metadata[:script_path] = main_entry_details[:script_path]
            end
      
            # 依赖信息
            raw_dep_script = dependencies_map[script_name]
            final_dep_display = nil
            if raw_dep_script
               final_dep_display = script_to_name_map[raw_dep_script] || raw_dep_script
            end
            
            # 不再读取 tracked_plugins，全面接纳缓存数据
            toolbar_names = metadata[:toolbars] || metadata[:captured_toolbars] || []
            menu_cmds = metadata[:menu_commands] || []
            plugin_icon = metadata[:icon]

            rich_toolbars_data = build_rich_toolbars.call(script_name, toolbar_names)

            @session_plugin_sizes ||= {}
            current_size = @session_plugin_sizes[script_name.to_sym]
      
            # 融合待检测状态
            is_pending = pending_map.key?(script_name)
            # 如果在待检队列中，以队列的目标状态为准；否则以物理真实状态为准
            display_enabled_state = is_pending ? (pending_map[script_name] == 'enabled') : main_entry_details[:is_enabled]

            if is_main_entry_here
              plugin_details = {
                **metadata,
                is_main_entry: true,
                is_loaded_in_memory: _is_plugin_loaded_in_memory?(script_name),
                menu_commands: menu_cmds,
                toolbars: toolbar_names,
                icon: plugin_icon,
                references: find_plugin_references(script_name),
                install_id: install_id,
                dependency_script: final_dep_display,
                rich_toolbars: rich_toolbars_data,
                size_bytes: current_size,
                
                # 注入前端所需状态
                is_enabled: display_enabled_state,
                is_pending_restart: is_pending
              }
              package_data[:plugins] << plugin_details
            else
              summary_details = {
                loader_script_name: script_name,
                name: metadata[:name],
                is_loaded_in_memory: _is_plugin_loaded_in_memory?(script_name),
                script_path: main_entry_details[:script_path],
                is_main_entry: false,
                main_entry_info: {
                  type: main_entry_details[:type],
                  owner_id: main_entry_details[:owner_id],
                  owner_name: main_entry_details[:owner_name],
                  loader_script_name: script_name
                },
                rich_toolbars: [],
                size_bytes: current_size,
                
                # 注入前端所需状态
                is_enabled: display_enabled_state,
                is_pending_restart: is_pending
              }
              package_data[:plugins] << summary_details
            end
          end

          # 开源纯本地版统一归入 local_packages（兼容旧版历史安装记录）
          local_packages << package_data
        end
      
        # --- 步骤 5: 处理孤立插件和系统插件 ---
        main_entry_map.each do |script_name, main_entry_details|
          next if main_entry_details[:type] == 'rbz'

          cached_info = disabled_cache[script_name.to_sym] || {}
      
          live_entity = all_live_plugins.find { |p| p[:loader_script_name] == script_name }
          metadata = {}
          if live_entity && live_entity[:is_enabled]
            # 补回被丢失的缓存富文本数据
            metadata = live_entity.dup
            metadata[:toolbars] = cached_info[:toolbars] || cached_info[:captured_toolbars] || []
            metadata[:menu_commands] = cached_info[:menu_commands] || []
            metadata[:icon] = cached_info[:icon] || cached_info["icon"]
          else
            metadata = disabled_cache[script_name.to_sym] ? disabled_cache[script_name.to_sym].dup : {}
            metadata[:loader_script_name] ||= script_name
            metadata[:name] ||= File.basename(script_name, '.*')
            metadata[:is_enabled] = main_entry_details[:is_enabled]
            metadata[:script_path] = main_entry_details[:script_path]
          end
          
          # 核心逻辑：获取并转换依赖信息 (同上)
          raw_dep_script = dependencies_map[script_name]
          final_dep_display = nil
          if raw_dep_script
             final_dep_display = script_to_name_map[raw_dep_script] || raw_dep_script
          end
          # 逻辑结束

          # 生成 rich_toolbars
          # 注意：散装插件的工具栏名称列表可能在 metadata[:toolbars] 中
          # 系统插件的工具栏名称在 PROTECTED_PLUGINS 中
          toolbar_names = []
          if main_entry_details[:type] == 'system' && PROTECTED_PLUGINS.key?(script_name)
             toolbar_names = PROTECTED_PLUGINS[script_name][:toolbars] || []
          else
             toolbar_names = metadata[:toolbars] || metadata[:captured_toolbars] || []
          end
          
          rich_toolbars_data = build_rich_toolbars.call(script_name, toolbar_names)

          # 核心补回：提取内存中已有的体积数据
          @session_plugin_sizes ||= {}
          current_size = @session_plugin_sizes[script_name.to_sym]
          # 补回结束
      
          # 融合待检测状态
          is_pending = pending_map.key?(script_name)
          display_enabled_state = is_pending ? (pending_map[script_name] == 'enabled') : main_entry_details[:is_enabled]
      
          plugin_details = {
            **metadata,
            is_main_entry: true,
            is_loaded_in_memory: _is_plugin_loaded_in_memory?(script_name),
            menu_commands: cached_info[:menu_commands] || [],
            references: find_plugin_references(script_name),
            dependency_script: final_dep_display,
            rich_toolbars: rich_toolbars_data,
            size_bytes: current_size,
            
            # 注入前端所需状态
            is_enabled: display_enabled_state,
            is_pending_restart: is_pending
          }
      
          if main_entry_details[:type] == 'system'
            sys_icon_data_uri = nil
            svg_icon_path = File.join(__dir__, 'ui', 'js', 'sys_icons', script_name.chomp('.rb') + '.svg')
            png_icon_path = File.join(__dir__, 'ui', 'js', 'sys_icons', script_name.chomp('.rb') + '.png')
            if File.exist?(svg_icon_path)
                svg_content = File.binread(svg_icon_path) rescue nil
                sys_icon_data_uri = "data:image/svg+xml;base64,#{Base64.strict_encode64(svg_content)}" if svg_content
            elsif File.exist?(png_icon_path)
                png_content = File.binread(png_icon_path) rescue nil
                sys_icon_data_uri = "data:image/png;base64,#{Base64.strict_encode64(png_content)}" if png_content
            end
            plugin_details[:iconDataUri] = sys_icon_data_uri
            plugin_details[:is_protected] = true
            # 系统插件的 toolbars 字段保留，用于兼容显示
            if PROTECTED_PLUGINS.key?(script_name)
              plugin_details[:toolbars] = PROTECTED_PLUGINS[script_name][:toolbars] || []
            end
            system_plugins << plugin_details
          else
            loose_plugins << plugin_details
          end
        end
      
        # --- 步骤 6: 准备管理器信息和最终数据 ---
        manager_info = system_plugins.find { |p| p[:loader_script_name] == 'InkStone_Manager.rb' }
        system_plugins.reject! { |p| p[:loader_script_name] == 'InkStone_Manager.rb' }
        manager_icon_data_uri = nil
        icon_path = File.join(__dir__, 'ICON', 'ICON_InkStoneManager.svg')
        if File.exist?(icon_path)
            svg_content = File.binread(icon_path) rescue nil
            manager_icon_data_uri = "data:image/svg+xml;base64,#{Base64.strict_encode64(svg_content)}" if svg_content
        end
        if manager_info
            manager_info[:version] = InkStone::PluginsManager::VERSION
            manager_info[:iconDataUri] = manager_icon_data_uri
        end
      
        unified_data = {
          manager_info: manager_info,
          local_packages: local_packages,
          loose_plugins: loose_plugins,
          system_plugins: system_plugins,
          managerIconDataUri: manager_icon_data_uri,
          untracked_count: untracked_scripts.length,
          untracked_scripts: untracked_scripts,
          pending_scripts: pending_list
        }
      
        if @uninstaller_dialog&.is_visible?
          @uninstaller_dialog.call_js('app.displayUnifiedView', unified_data)
        end
      end

      # --- 新增：批量将未探测插件加入队列 ---
      def batch_schedule_untracked_plugins(script_paths)
        return unless script_paths && !script_paths.empty?
        
        count = script_paths.length
        result = UI.messagebox("发现了 #{count} 个未探测工具栏信息的插件。\n\n是否将它们全部加入待探测队列？\n(需要重启 SketchUp)", MB_YESNO)
        
        if result == IDYES
          schedule_plugins_for_detection(script_paths)
        end
      end

      # 2. 请求“插件集”视图的数据
      def request_collection_details(box_id, need_pool = true)
        box_manifest = @config_manager.load_box_manifest(box_id)
        added_names = box_manifest ? box_manifest[:toolbar_order] : []
        
        # 正确提取并丰满快捷方式数据
        # 1. 修正键名：ConfigManager 中存的是 :plugins 而不是 :shortcuts
        raw_shortcuts = box_manifest ? (box_manifest[:plugins] || []) : []
        
        # 2. 数据丰满：因为数据库里只存了脚本名，我们需要为前端补全名称和图标
        if !raw_shortcuts.empty?
          plugin_cache = @config_manager.load_cached_plugins_info
          db = @config_manager.instance_variable_get(:@db)
          
          # 建立真实的名称字典
          filename_to_name = {}
          begin
            query = "SELECT tp.loader_script_name, ir.name FROM tracked_plugins tp JOIN install_records ir ON tp.install_id = ir.id"
            db.execute(query).each { |row| filename_to_name[row['loader_script_name']] = row['name'] }
          rescue; end
          
          raw_shortcuts.each do |shortcut|
            display_info = shortcut[:display_info] || {}
            script_name = display_info[:loader_script_name]
            next unless script_name
            
            cached_data = plugin_cache[script_name.to_sym] || {}
            
            # 补全名称
            if display_info[:name].nil? || display_info[:name].empty?
              display_info[:name] = filename_to_name[script_name] || cached_data[:name] || File.basename(script_name, '.*')
            end
            
            # 补全图标
            shortcut[:icon] = cached_data[:icon] || cached_data["icon"]
            
            # 回写
            shortcut[:display_info] = display_info
          end
        end
        
        # 构建极速基础载荷
        payload = {
          box_id: box_id,
          box_name: box_manifest ? box_manifest[:box_name] : "当前工具集",
          added_toolbar_names: added_names,
          has_ink_support: _has_ink_support?,
          shortcuts: raw_shortcuts # 使用丰满后的真实数据库数据
        }

        # 只有当前端明确表示需要（首次加载 或 发生了全局刷新）时，才执行那套地狱级的全盘扫描
        if need_pool
          payload[:all_toolbars_data] = _prepare_all_toolbars_data()
        end
        
        @uninstaller_dialog.call_js('app.displayCollectionView', payload) if @uninstaller_dialog
      end

      # ============================================================================
      # 核心数据引擎：获取并组装全量工具栏图鉴数据
      # ============================================================================
      def _prepare_all_toolbars_data
        # 1. 准备基础数据
        all_toolbars_with_icons = @toolbar_sandbox.get_all_toolbars_with_icons

        # 新增介入：融合拦截器中“存活”的工具栏
        if defined?(::InkStone::ToolbarCatcher)
          captured_tbs = ::InkStone::ToolbarCatcher.captured_toolbars.values
          parsed_captured = self.class.parse_toolbar_rich_info(captured_tbs)
          
          existing_names = all_toolbars_with_icons.map { |tb| tb[:name].to_s }
          parsed_captured.each do |ptb|
            unless existing_names.include?(ptb["name"].to_s)
              all_toolbars_with_icons << { name: ptb["name"], icons: ptb["icons"] }
            end
          end
        end

        active_toolbar_names = all_toolbars_with_icons.map { |tb| tb[:name] }.to_set
        
        # 加载缓存
        raw_cache = @config_manager.load_cached_plugins_info
        plugins_root = Sketchup.find_support_file('Plugins')
        
        # --- [关键步骤 0]：构建查找表并进行“数据清洗” ---
        cache_lookup_map = {}
        clean_cache = {} 

        raw_cache.each do |key, data|
          clean_data = data.is_a?(Array) ? data.first : data
          next unless clean_data.is_a?(Hash)

          clean_cache[key] = clean_data
          
          normalized_key = key.to_s.downcase
          cache_lookup_map[normalized_key] = clean_data
        end

        # 构建扩展名称映射
        loaded_extension_names = {}
        Sketchup.extensions.each do |ext|
          path = ext.instance_variable_get(:@extension_path)
          if path
            loaded_extension_names[File.basename(path)] = ext.name
          end
        end
      
        # --- 归属关系查找表 ---
        toolbar_ownership_map = {}

        # ==========================================================================
        # S. 系统保护插件
        # ==========================================================================
        PROTECTED_PLUGINS.each do |script_name, info|
          display_name = File.basename(script_name, '.*')
          if script_name == 'InkStone_Manager.rb'
            display_name = 'Ink 青砚集'
          elsif script_name.start_with?('su_')
            display_name = script_name.sub('su_', '').capitalize.chomp('.rb')
          end

          owner_info = {
            plugin_name: display_name,
            is_enabled: true,
            script_path: File.join(plugins_root, script_name),
            loader_name: script_name,
            is_system: true,
            system_text: '核心组件',
            type_label: info[:type_label]
          }

          (info[:toolbars] || []).each do |tb_name|
            toolbar_ownership_map[tb_name.to_s] = owner_info
          end
        end
        
        # ==========================================================================
        # A. 第一类：已安装插件 (Tracked)
        # ==========================================================================
        db = @config_manager.instance_variable_get(:@db)
        if db
          query = "SELECT loader_script_name, captured_toolbars FROM tracked_plugins"
                    
          db.execute(query).each do |row|
            original_script_name = row['loader_script_name']
            next unless original_script_name
            
            db_toolbars = JSON.parse(row['captured_toolbars'] || '[]') rescue []
            
            cache_toolbars = []
            normalized_name = original_script_name.downcase
            
            cached_data = cache_lookup_map[normalized_name]
            
            if cached_data.nil? && normalized_name.match?(/\.(rb|rbs|rbe|rb!|rbs!|rbe!)$/)
               basename_key = normalized_name.sub(/\.(rb|rbs|rbe|rb!|rbs!|rbe!)$/, '')
               cached_data = cache_lookup_map[basename_key]
            end

            if cached_data.nil? && !normalized_name.match?(/\.(rb|rbs|rbe|rb!|rbs!|rbe!)$/)
               cached_data = cache_lookup_map["#{normalized_name}.rb"]
            end

            if cached_data
               cache_toolbars = cached_data[:toolbars] || cached_data[:captured_toolbars] || []
               if cache_toolbars.empty? && cached_data[:toolbar_previews].is_a?(Hash)
                  cache_toolbars = cached_data[:toolbar_previews].keys.map(&:to_s)
               end
            end

            final_toolbars = (db_toolbars | cache_toolbars).map { |t| t.to_s.strip }.uniq
            
            display_name = loaded_extension_names[original_script_name] || 
                           (cached_data ? cached_data[:name] : nil) || 
                           File.basename(original_script_name, '.*')
            
            enabled_path = File.join(plugins_root, original_script_name)
            is_enabled = File.exist?(enabled_path)
            actual_path = is_enabled ? enabled_path : "#{enabled_path}!"
            
            info = { 
              plugin_name: display_name, 
              is_enabled: is_enabled, 
              script_path: actual_path, 
              loader_name: original_script_name 
            }
            
            final_toolbars.each do |tb| 
              toolbar_ownership_map[tb] = info 
            end
          end
        end
        
        # ==========================================================================
        # B. 第二类：散装插件 (Loose)
        # ==========================================================================
        clean_cache.each do |script_sym, data|
          script_name = data[:loader_script_name] || script_sym.to_s
          
          tbs = data[:toolbars] || data[:captured_toolbars] || []
          
          if tbs.empty? && data[:toolbar_previews].is_a?(Hash)
             tbs = data[:toolbar_previews].keys.map(&:to_s)
          end
          
          next if tbs.empty?
          
          display_name = loaded_extension_names[script_name] || 
                         data[:name] || 
                         File.basename(script_name, '.*')
          
          enabled_path = File.join(plugins_root, script_name)
          is_enabled = File.exist?(enabled_path)
          actual_path = is_enabled ? enabled_path : "#{enabled_path}!"
      
          info = { plugin_name: display_name, is_enabled: is_enabled, script_path: actual_path, loader_name: script_name }
          
          tbs.each do |tb|
            toolbar_ownership_map[tb.to_s] ||= info 
          end
        end
      
        # ==========================================================================
        # 3. 组装 UI 列表与离线图标
        # ==========================================================================
        offline_toolbars_map = {}
        
        clean_cache.each_value do |data|
          known_toolbar_names = data[:toolbars] || data[:captured_toolbars] || []
          if known_toolbar_names.empty? && data[:toolbars_atomic].is_a?(Array)
             known_toolbar_names = data[:toolbars_atomic].map { |t| t[:name] || t["name"] }
          elsif known_toolbar_names.empty? && data[:toolbar_previews].is_a?(Hash)
             known_toolbar_names = data[:toolbar_previews].keys.map(&:to_s)
          end

          atomic_data = data[:toolbars_atomic]
          previews = data[:toolbar_previews] || {}
          
          known_toolbar_names.each do |tb_name_raw|
            tb_name = tb_name_raw.to_s
            next if active_toolbar_names.include?(tb_name)
            
            formatted_icons = []
            if atomic_data
              tb_atomic = atomic_data.find { |t| t[:name] == tb_name || t["name"] == tb_name }
              if tb_atomic
                icons_list = tb_atomic[:icons] || tb_atomic["icons"] || []
                formatted_icons = icons_list.map do |icon_hash|
                  { 
                    icon_data_uri: icon_hash[:icon_data_uri] || icon_hash["icon_data_uri"], 
                    tooltip: icon_hash[:tooltip] || icon_hash["tooltip"] 
                  }
                end
              end
            else
              icon_list = previews[tb_name] || previews[tb_name.to_sym]
              if icon_list && icon_list.is_a?(Array)
                formatted_icons = icon_list.map { |uri| { icon_data_uri: uri, tooltip: tb_name } }
              end
            end
            
            offline_toolbars_map[tb_name] = {
              name: tb_name,
              icons: formatted_icons,
              is_offline: true,
              no_icon_hint: formatted_icons.empty?
            }
          end
        end

        # 新增：查询所有工具栏在各个标签页（Box）中的收纳情况
        toolbar_usage_map = {}
        if db
          begin
            query = <<-SQL
              SELECT b.name AS box_name, b.custom_icon, b.toolbar_order, t.name AS tab_name, t.emoji AS tab_emoji
              FROM boxes b
              LEFT JOIN tabs t ON b.tab_id = t.id
            SQL
            
            db.execute(query).each do |row|
              box_name = row['box_name'].to_s
              tab_name = row['tab_name'].to_s
              tab_name = "未分类" if tab_name.empty?
              tab_emoji = row['tab_emoji'] || '📁'
              box_icon = row['custom_icon']
              order_json = row['toolbar_order']
              
              next if order_json.nil? || order_json.strip.empty?
              
              begin
                tb_names = JSON.parse(order_json)
                if tb_names.is_a?(Array)
                  tb_names.each do |tb_name|
                    tb_name_str = tb_name.to_s
                    toolbar_usage_map[tb_name_str] ||= []
                    
                    unless toolbar_usage_map[tb_name_str].any? { |info| info[:box_name] == box_name && info[:tab_name] == tab_name }
                      toolbar_usage_map[tb_name_str] << {
                        box_name: box_name,
                        tab_name: tab_name,
                        tab_emoji: tab_emoji,
                        box_icon: box_icon
                      }
                    end
                  end
                end
              rescue JSON::ParserError
              end
            end
          rescue => e
            puts "[青砚集] 获取工具栏收纳数据失败: #{e.message}"
          end
        end
        
        all_toolbars_with_icons.concat(offline_toolbars_map.values)
        
        all_toolbars_with_icons.each do |tb|
          tb_name_str = tb[:name].to_s
          owner_info = toolbar_ownership_map[tb_name_str]
          
          if owner_info
            tb[:owner_plugin_name] = owner_info[:plugin_name]
            tb[:owner_is_enabled] = owner_info[:is_enabled]
            tb[:owner_script_path] = owner_info[:script_path]
            tb[:owner_type_label] = owner_info[:type_label]
            tb[:owner_is_system] = owner_info[:is_system]
            tb[:owner_system_text] = owner_info[:system_text]
          end
        end

        # 5. 集成 InkToolbar
        ink_workflows_data = _fetch_all_ink_toolbars_for_ui
        ink_workflows_data.each do |ink_tb|
          existing_tb = all_toolbars_with_icons.find { |t| t[:name] == ink_tb[:name] }
          if existing_tb
            existing_tb[:owner_plugin_name] = ink_tb[:ink_owner_name]
            existing_tb[:owner_type_label] = ink_tb[:ink_type_label]
            existing_tb[:owner_is_system] = true
            existing_tb[:owner_system_text] = " "
            existing_tb[:owner_type] = ink_tb[:owner_type]
          else
            new_tb_entry = {
              name: ink_tb[:name],
              icons: ink_tb[:icons],
              owner_plugin_name: ink_tb[:ink_owner_name],
              owner_type_label: ink_tb[:ink_type_label],
              owner_is_system: true,
              owner_system_text: " ",
              owner_type: ink_tb[:owner_type],
              is_active: false
            }
            all_toolbars_with_icons << new_tb_entry
          end
        end

        # 6. 兜底 (设置未识别)
        all_toolbars_with_icons.each do |tb|
          if tb[:owner_plugin_name].nil? || tb[:owner_plugin_name].empty?
            tb[:owner_plugin_name] = "❗未检测到归属插件"
            tb[:owner_type_label] = " "
            tb[:owner_is_system] = true 
            tb[:owner_system_text] = " "
          end
        end

        # 7. 终极修复：统一挂载收纳信息
        all_toolbars_with_icons.each do |tb|
          tb_name_str = tb[:name].to_s
          tb[:included_in_boxes] = toolbar_usage_map[tb_name_str] || []
        end
        
        all_toolbars_with_icons.sort_by! { |tb| tb[:name].to_s.downcase }
        
        # 返回装配好的终极图鉴数据
        all_toolbars_with_icons
      end

      # 1. 迁移整个 RBZ 插件包从沙箱到根目录 (V8 - 精确清理共享文件夹版)
      def move_rbz_package_from_sandbox_to_root(sandbox_id, managed_plugin_id)
        # --- 步骤 1: 信息收集 ---
        plugins_root = Sketchup.find_support_file('Plugins')
        sandbox_path = @config_manager.get_box_path(sandbox_id)
        plugin_entry = @config_manager.get_sandbox_plugin_record(managed_plugin_id) #
        unless plugin_entry && plugin_entry.dig(:display_info, :contained_plugins)
            UI.messagebox("错误：无法获取插件包信息。")
            return
        end
        items_in_package = plugin_entry.dig(:display_info, :root_items) || [] # 原始包含的所有项
        contained_plugins = plugin_entry.dig(:display_info, :contained_plugins) || []
        rbz_name_for_messages = plugin_entry[:rbz_name] || "选定的插件包"
      
        # --- 步骤 2: 强制性预检查 (检查引导脚本冲突) ---
        conflicting_loader = contained_plugins.find do |plugin|
          loader_name = plugin[:loader_script_name]
          next unless loader_name
          File.exist?(File.join(plugins_root, loader_name)) || File.exist?(File.join(plugins_root, "#{loader_name}!"))
        end
      
        if conflicting_loader
          UI.messagebox("操作中止：Plugins 目录中已存在同名插件引导脚本 '#{conflicting_loader[:loader_script_name]}' (或其禁用版本)。\n\n请先处理该冲突插件，再尝试迁移。")
          return # 发现冲突，强制中止
        end
      
        # --- 步骤 3: 执行文件复制 (复制所有项，尝试覆盖，失败则跳过) ---
        successfully_copied_items = []
        skipped_copy_items = [] # 因目标覆盖失败而跳过的项
        operation_errors = [] # 收集操作过程中的错误信息
      
        begin
          items_in_package.each do |item|
            source = File.join(sandbox_path, item)
            destination = File.join(plugins_root, item)
      
            next unless File.exist?(source) || Dir.exist?(source) # 只处理存在的源
      
            begin
               # 尝试删除目标（如果存在）以实现覆盖
               if Dir.exist?(destination)
                 FileUtils.rm_rf(destination)
               elsif File.exist?(destination)
                 FileUtils.rm_f(destination)
               end
      
               # 执行复制
               if Dir.exist?(source)
                  FileUtils.cp_r(source, destination) #
               else
                  FileUtils.cp(source, destination)   #
               end
               successfully_copied_items << item # 记录成功复制的项
            rescue => copy_error
               # 复制/覆盖失败
               puts "警告：复制 '#{item}' 时覆盖目标失败 (可能被占用): #{copy_error.message}"
               operation_errors << "复制 '#{item}' 失败: #{copy_error.message}"
               skipped_copy_items << item # 记录为跳过
            end
          end
        rescue => e # 捕获代码逻辑自身的错误
          UI.messagebox("迁移文件复制操作中发生意外错误: #{e.message}\n\n请检查控制台获取详细信息。")
          puts "迁移复制意外错误: #{e.message}\n#{e.backtrace.join("\n")}"
          return
        end
      
        # --- 步骤 4: 在 install_registry 中创建新记录 ---
        # (代码不变，root_items 记录原始列表)
        new_install_id = SecureRandom.uuid
        registry_entry = {
          id: new_install_id,
          rbz_name: plugin_entry[:rbz_name],
          name: plugin_entry.dig(:display_info, :name),
          description_short: plugin_entry.dig(:display_info, :description_short),
          icon_base64: plugin_entry.dig(:display_info, :icon_base64),
          installed_marketplace_version: nil,
          installed_at: Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
          root_items: items_in_package.sort,
          tracked_loaders: contained_plugins,
          source: 'local',
          marketplace_plugin_id: nil
        }
        registry = @config_manager.load_install_registry #
        registry[new_install_id.to_sym] = registry_entry
        @config_manager.save_install_registry(registry) #
      
        # --- 步骤 5: 确保插件脚本启用并立即加载 ---
        # (代码不变，尝试重命名禁用脚本，Sketchup.require 加载，清理缓存)
        disabled_cache = @config_manager.load_cached_plugins_info #
        cache_changed = false
        successfully_loaded_scripts = []
        contained_plugins.each do |plugin|
          loader_name = plugin[:loader_script_name]
          next unless loader_name
          final_path_in_plugins = File.join(plugins_root, loader_name)
          final_disabled_path = "#{final_path_in_plugins}!"
          if File.exist?(final_disabled_path)
             begin
               File.rename(final_disabled_path, final_path_in_plugins)
               puts "信息：已重命名脚本 '#{loader_name}' 为启用状态。"
             rescue => rename_error
               puts "警告：尝试重命名脚本 '#{loader_name}' 为启用状态失败: #{rename_error.message}"
               operation_errors << "启用脚本 '#{loader_name}' 失败: #{rename_error.message}"
               next
             end
          end
          if File.exist?(final_path_in_plugins)
            begin
              load_result = Sketchup.require(final_path_in_plugins) #
              puts "信息：尝试加载脚本 '#{loader_name}' (结果: #{load_result})..."
              successfully_loaded_scripts << loader_name
              if disabled_cache.delete(loader_name.to_sym)
                cache_changed = true
              end
            rescue LoadError => load_error
                puts "警告：加载迁移后的脚本 '#{loader_name}' 失败: #{load_error.message}"
                operation_errors << "加载 '#{loader_name}' 失败: #{load_error.message}"
            rescue => other_error
                puts "警告：执行迁移后的脚本 '#{loader_name}' 时内部出错: #{other_error.message}"
                operation_errors << "执行 '#{loader_name}' 出错: #{other_error.message}"
            end
          else
            puts "警告：最终启用的脚本路径 '#{final_path_in_plugins}' 未找到 (可能复制失败或被跳过)，无法加载。"
            if disabled_cache.delete(loader_name.to_sym) # 同样清理缓存
               cache_changed = true
            end
          end
        end
        @config_manager.save_cached_plugins_info(disabled_cache) if cache_changed #
      
        # --- 步骤 6: 清理沙箱 ---
        # 6a. 从数据库删除旧记录
        success_db_delete = @config_manager.remove_sandbox_plugin_record(managed_plugin_id) #
        unless success_db_delete
            puts "警告：未能从数据库中删除旧的沙箱插件记录 (ID: #{managed_plugin_id})"
        end
      
        # 6b. 清理沙箱物理文件 (精确清理)
        # 核心修改
        trash_path = File.join(@config_manager.plugins_path, ".trash") #
        FileUtils.mkdir_p(trash_path) unless Dir.exist?(trash_path) #
        failed_to_delete_from_sandbox = []
        skipped_shared_folders_in_sandbox = [] # 记录因共享而跳过清理的文件夹
      
        items_in_package.each do |item|
           item_path_in_sandbox = File.join(sandbox_path, item)
           # 只处理沙箱中还存在的项
           next unless File.exist?(item_path_in_sandbox) || Dir.exist?(item_path_in_sandbox)
      
           # **检查是否为共享文件夹**
           is_folder = Dir.exist?(item_path_in_sandbox)
           is_shared_in_sandbox = is_folder && _is_folder_shared_in_sandbox(sandbox_id, managed_plugin_id, item) #
      
           if is_shared_in_sandbox
             # 如果是共享文件夹，则跳过清理
             skipped_shared_folders_in_sandbox << item
             puts "信息：共享文件夹 '#{item}' 将保留在沙箱中。"
             next # 继续下一个item
           end
      
           # 如果不是共享文件夹 (或者只是一个文件)，则尝试删除
           begin
             FileUtils.rm_rf(item_path_in_sandbox) #
             raise "Deletion failed silently" if File.exist?(item_path_in_sandbox) || Dir.exist?(item_path_in_sandbox)
           rescue
             # 删除失败，尝试移动到垃圾桶
             begin
               destination_in_trash = File.join(trash_path, "#{File.basename(item_path_in_sandbox)}_#{Time.now.to_i}")
               FileUtils.mv(item_path_in_sandbox, destination_in_trash) #
               puts "信息：无法删除沙箱中的 '#{item}'，已移入垃圾桶。"
             rescue => move_to_trash_error
               puts "严重警告：无法删除也无法移动沙箱中的 '#{item}' 到垃圾桶: #{move_to_trash_error.message}"
               failed_to_delete_from_sandbox << item
               operation_errors << "清理沙箱 '#{item}' 失败: #{move_to_trash_error.message}"
             end
           end
        end
      
        # --- 步骤 7: 用户反馈 ---
        success_message = "插件包 '#{rbz_name_for_messages}' 已成功迁移。"
        if successfully_loaded_scripts.empty? && !contained_plugins.empty?
            success_message += "\n\n注意：迁移后的插件脚本未能成功加载，可能需要重启 SketchUp。"
        elsif successfully_loaded_scripts.length < contained_plugins.length
            success_message += "\n\n部分插件脚本已加载，建议重启 SketchUp 以确保所有插件可用。"
        else
            success_message += "\n迁移后的插件已自动加载。"
        end
      
        if !skipped_copy_items.empty? # Target occupied during copy
            success_message += "\n\n以下文件/文件夹因目标位置被占用而未被覆盖：\n- #{skipped_copy_items.uniq.join("\n- ")}"
        end
        # 新增共享文件夹保留提示
        if !skipped_shared_folders_in_sandbox.empty?
            success_message += "\n\n以下共享文件夹已保留在原插件包中：\n- #{skipped_shared_folders_in_sandbox.uniq.join("\n- ")}"
        end
        if !failed_to_delete_from_sandbox.empty? # Source occupied during cleanup
            success_message += "\n\n以下原始文件/文件夹因被占用无法清理，已保留在原插件包中：\n- #{failed_to_delete_from_sandbox.uniq.join("\n- ")}"
        end
        if !operation_errors.empty?
             success_message += "\n\n操作过程中遇到以下问题 (详情请查看Ruby控制台)：\n- #{operation_errors.uniq.join("\n- ")}"
        end
        UI.messagebox(success_message)
      
        # 刷新两个视图
        request_uninstallable_items(sandbox_id) #
        request_unified_plugin_view #
      end

      # (#) 新增辅助方法：仅移除快捷方式引用，保留工具栏引用
      def remove_shortcut_references_only(loader_script_name)
        db = @config_manager.instance_variable_get(:@db)
        return unless db

        begin
          # --- 核心修正：使用与 find_plugin_references 相同的、正确的搜索模式 ---
          # 在 display_info 的 JSON 字符串中精确查找 loader_script_name
          search_pattern = "%\"loader_script_name\":\"#{loader_script_name}\"%"
          
          puts "青砚集: 正在清理对 '#{loader_script_name}' 的快捷方式引用..."
          
          # --- 核心修正：使用正确的局部变量 `db` ---
          db.execute("DELETE FROM shortcuts WHERE display_info LIKE ?", search_pattern)
          
          # --- 核心修正：使用正确的局部变量 `db` ---
          changes = db.changes
          puts "青砚集: 清理完成。共移除 #{changes} 个快捷方式引用。"
        rescue => e
          puts "青砚集: 清理快捷方式引用时发生数据库错误: #{e.message}"
        end
      end

      # V4: 采用新的、更可靠的逻辑来创建快捷方式和添加工具栏
      def create_root_shortcut_in_box(data)
        script_path = data['script_path']
        destination_box_id = data['box_id']
        return unless script_path && destination_box_id
        
        collection_manifest = @config_manager.load_box_manifest(destination_box_id)
        
        # 修正 target_path 的比较，只比较文件名部分，更可靠
        target_path_filename = File.basename(script_path)
        is_duplicate = (collection_manifest[:plugins] || []).any? do |shortcut|
          File.basename(shortcut[:target_path]) == target_path_filename
        end

        if is_duplicate
          UI.messagebox("操作失败：该插件的快捷方式已存在于此工具集中。")
          return
        end

        loader_script_name = File.basename(script_path, '!')
        
        # 步骤 1: (保持) 检查缓存是否存在，确保这是一个已知的禁用插件
        cache = @config_manager.load_cached_plugins_info
        unless cache.key?(loader_script_name.to_sym)
          UI.messagebox("创建快捷方式失败：找不到该禁用插件的缓存信息。请尝试先启用再禁用该插件以生成缓存。")
          return
        end
        
        # 步骤 2: (保持) 从 install_registry 查找工具栏信息
        toolbars_to_add = []
        registry = @config_manager.load_install_registry
        registry.each_value do |entry|
          loader = (entry[:tracked_loaders] || []).find { |l| l[:loader_script_name] == loader_script_name }
          if loader && loader[:captured_toolbars]
            toolbars_to_add = loader[:captured_toolbars]
            break
          end
        end
        
        # 步骤 3: (核心修正) 准备并保存只包含“指针”的快捷方式
        shortcut_data = {
          type: :root_shortcut,
          target_path: script_path,
          # 只保存 loader_script_name，不再保存完整的 display_info
          display_info: { loader_script_name: loader_script_name }, 
          install_id: nil 
        }
        success = @config_manager.add_shortcut_to_collection(destination_box_id, shortcut_data)
        
        if success
          # 步骤 4: (保持) 将工具栏添加到工具集的顶层 order 列表中
          @config_manager.add_toolbars_to_box_order(destination_box_id, toolbars_to_add) unless toolbars_to_add.empty?
          
          UI.messagebox("已在插件集 '#{collection_manifest[:box_name]}' 中创建快捷方式。")
          request_unified_plugin_view
        else
          UI.messagebox("创建快捷方式失败。")
        end
      end

      # ============================================================================
      # 处理器 1：通过系统原生对话框选择并安装本地插件
      # ============================================================================
      def select_and_install_local_rbz
        if @is_installing_with_deps
          puts "[INFO] 安装锁已激活，本次直接安装请求被忽略。"
          return
        end
        @is_installing_with_deps = true
      
        chosen_path = UI.openpanel("选择要安装的本地插件 (*.rbz)", nil, "*.rbz")
        unless chosen_path
          @is_installing_with_deps = false 
          return
        end
      
        original_filename = File.basename(chosen_path)
      
        # 直接呼叫统一原生安装漏斗
        _unified_rbz_install_to_root(chosen_path, { original_filename: original_filename }) do |install_id|
          begin
            if install_id
              request_unified_plugin_view if @uninstaller_dialog&.is_visible?
            end
          ensure
            @is_installing_with_deps = false 
            refresh_all_dialogs
          end
        end
      end

      # ============================================================================
      # 处理器 2：处理前端 HTML 拖拽触发的本地直装
      # ============================================================================
      def install_rbz_direct(data)
        if @is_installing_with_deps
          puts "[INFO] 安装锁已激活，本次直接安装请求被忽略。"
          return
        end
        @is_installing_with_deps = true
      
        rbz_base64 = data['rbz_base64'] || data[:rbz_base64]
        original_filename = data['original_filename'] || data[:original_filename]
        
        unless rbz_base64 && original_filename
          @is_installing_with_deps = false
          return
        end
      
        # 将前端传来的 Base64 转化为临时 RBZ 文件
        temp_file_path = _create_temp_rbz_from_base64(rbz_base64)
        unless temp_file_path
          @is_installing_with_deps = false
          return
        end
        
        # 直接呼叫统一原生安装漏斗
        _unified_rbz_install_to_root(temp_file_path, { original_filename: original_filename }) do |install_id|
          begin
            if install_id
               request_unified_plugin_view if @uninstaller_dialog&.is_visible?
            end
          ensure
            File.delete(temp_file_path) if File.exist?(temp_file_path)
            @is_installing_with_deps = false 
            refresh_all_dialogs
          end
        end
      end

      # 处理器 3: 创建新插件包并安装 (加锁)
      def install_rbz_as_new_sandbox(data)
        if @is_installing_with_deps
          puts "[INFO] 安装锁已激活，本次新建插件包安装请求被忽略。"
          return
        end
        @is_installing_with_deps = true
      
        rbz_base64 = data['rbz_base64']
        original_filename = data['original_filename']
        
        unless rbz_base64 && original_filename
          @is_installing_with_deps = false
          return 
        end
      
        temp_file_path = _create_temp_rbz_from_base64(rbz_base64)
        unless temp_file_path
          @is_installing_with_deps = false
          return 
        end
      
        begin
          active_tab_id = data['active_tab_id']
          unless active_tab_id
             return # ensure 会处理解锁
          end
          
          # 1. 创建沙箱
          temp_name = "正在安装-#{Time.now.to_i}"
          new_box_id = @config_manager.create_sandbox(temp_name, active_tab_id)
          unless new_box_id
             return # ensure 会处理解锁
          end
      
          # 2. 执行安装
          plugin_data = _execute_install_to_sandbox(new_box_id, temp_file_path, original_filename)
          
          # 3. 确定最终名称
          name_parts = _determine_final_box_name(
              install_result: plugin_data,
              rbz_filename: original_filename
            )
          
          # 4. 自动设置图标
          _auto_set_icon_after_install(new_box_id, plugin_data)
          
          # 5. 重命名并刷新
          rename_box(new_box_id, name_parts[:name], name_parts[:subtitle])
          refresh_all_dialogs
          request_unified_plugin_view if plugin_data && @uninstaller_dialog&.is_visible?
          request_box_content(new_box_id, true, true)
      
        ensure
          File.delete(temp_file_path) if File.exist?(temp_file_path)
          @is_installing_with_deps = false # 释放锁
        end
      end

      def drop_on_sandbox(data)
        if @is_installing_with_deps
          puts "[INFO] 安装锁已激活，本次沙箱拖拽安装请求被忽略。"
          return
        end
        @is_installing_with_deps = true

        rbz_base64 = data['rbz_base64']
        temp_file_path = _create_temp_rbz_from_base64(rbz_base64)
        unless temp_file_path
          @is_installing_with_deps = false
          return
        end

        begin
          _execute_install_to_sandbox(data['sandbox_id'], temp_file_path, data['original_filename'])
        ensure
          File.delete(temp_file_path) if File.exist?(temp_file_path)
          @is_installing_with_deps = false
        end
      end

      # 新增方法：处理从主界面发起的管理请求 (V2 - 修复版)
      def manage_box(box_id)
        display_data = @config_manager.get_display_data
        box_data = display_data.dig(:boxes, box_id.to_sym)
        return unless box_data
        
        box_type = box_data[:type] || 'sandbox'
        
        @uninstaller_dialog ||= UninstallerDialog.new(self)
        @uninstaller_dialog.show({ type: box_type, id: box_id })
        perform_background_data_sync
      end

      def update_box_orders_after_drag(data)
        source_tab = data['source_tab']
        dest_tab = data['dest_tab']
        
        # 将两个更新后的标签页数据传递给 ConfigManager 一次性保存
        success = @config_manager.update_box_orders_for_tabs([source_tab, dest_tab])
        
        # 保存成功后，刷新所有界面
        refresh_all_dialogs if success
      end
      
      # 负责清理所有引用和禁用状态，恢复SketchUp插件环境
      def execute_clean_references
        begin
          plugins_root = Sketchup.find_support_file('Plugins')
          return unless plugins_root && Dir.exist?(plugins_root)

          disabled_plugins = Dir.glob(File.join(plugins_root, "*.{rb!,rbs!,rbe!}"))

          if disabled_plugins.empty?
            UI.messagebox("未发现任何被禁用的插件，无需清理。")
            return
          end

          puts "青砚集: 开始执行清理流程，共找到 #{disabled_plugins.length} 个被禁用的插件..."

          disabled_plugins.each do |script_path|
            toggle_root_plugin_enabled(script_path, true, suppress_prompt: true)
          end
          
          UI.messagebox("清理完成！\n\n所有 #{disabled_plugins.length} 个插件均已恢复为启用状态，其快捷方式引用也已从工具集中移除。\n\n建议重启SketchUp以确保所有更改完全生效。")

        rescue => e
          UI.messagebox("清理过程中发生错误: #{e.message}")
          puts "青砚集: 清理引用时出错: #{e.message}\n#{e.backtrace.join("\n")}"
        end
        
        # 刷新所有可能打开的UI界面
        refresh_all_dialogs
        
        # 额外发送一个特定视图的刷新指令
        if @uninstaller_dialog&.is_visible?
          @uninstaller_dialog.call_js('app.refreshUnifiedViewIfActive')
        end
      end

      def open_about_dialog
        # 1. 定义图标路径 (相对于 Ink_controller.rb 文件)
        #    请确保这个相对路径是正确的！如果 Ink_controller.rb 在子目录，你可能需要调整 '..' 的数量。
        icon_path = File.join(__dir__, 'ICON', 'ICON_InkStoneManager.svg')
    
        # 2. 读取文件内容，编码为 Base64 Data URI
        icon_data_uri = nil
        if File.exist?(icon_path)
          begin
            svg_content = File.binread(icon_path) # 使用 binread 确保正确读取
            base64_string = Base64.strict_encode64(svg_content)
            icon_data_uri = "data:image/svg+xml;base64,#{base64_string}"
          rescue => e
            puts "青砚集错误: 读取或编码 '关于' 图标失败: #{e.message}"
            # icon_data_uri 保持为 nil
          end
        else
           puts "青砚集警告: '关于' 图标未找到: #{icon_path}"
           # icon_data_uri 保持为 nil
        end
    
        # 3. 将 icon_data_uri 添加到 about_data 哈希中
        about_data = {
          version: InkStone::PluginsManager::VERSION,
          pluginName: InkStone::PluginsManager::AboutData::PLUGIN_NAME,
          editionLabel: InkStone::PluginsManager::AboutData::EDITION_LABEL,
          engName: InkStone::PluginsManager::AboutData::ENG_NAME,
          author: InkStone::PluginsManager::AboutData::AUTHOR,
          websiteUrl: InkStone::PluginsManager::AboutData::WEBSITE_URL,
          licenseName: InkStone::PluginsManager::AboutData::LICENSE_NAME,
          description: InkStone::PluginsManager::AboutData::DESCRIPTION,
          iconDataUri: icon_data_uri
        }
        # 4. 调用 JavaScript 函数，传递包含图标数据的新 about_data
        @dialog_manager.call_js('app.showAboutModal', about_data)
      end

      # --- 修改：临时加载沙箱内的散装插件 (捕获信息并刷新) ---
      def temporarily_load_sandbox_plugin(data)
        script_path = data['script_path']
        box_id = data['box_id']
        unless script_path && box_id && File.exist?(script_path)
          UI.messagebox("错误：无法找到要加载的插件脚本。")
          return
        end
      
        box_path = @config_manager.get_box_path(box_id) #
        script_name = File.basename(script_path)
        load_successful = false
        live_plugin_data = {} # 存储从内存获取的信息
        captured_toolbars = [] # 存储捕获的工具栏名称
      
        # 新增：在加载前捕获快照
        snapshot_before = @toolbar_sandbox.capture_current_commands #
      
        begin
          $LOAD_PATH.unshift(box_path) unless $LOAD_PATH.include?(box_path) #
          Sketchup.require(script_path) #
          load_successful = true
      
          # 加载成功后，立即捕获实时信息
          live_plugin_data = identify_single_root_plugin(script_path) #
          # 捕获新工具栏 (确保 hide: true 以避免干扰)
          new_toolbars_objs, snapshot_after = @toolbar_sandbox.capture_and_get_new_toolbars_data(snapshot_before, hide: false) #
          captured_toolbars = new_toolbars_objs.map { |tb| tb[:name] } # 只取名称
      
          # 将捕获到的命令存入主缓存，以便后续执行
          @captured_command_cache.merge!(snapshot_after) if snapshot_after #
      
          # 将实时数据存入临时缓存
          @temporary_plugin_data_cache[script_path] = {
            **live_plugin_data, # 解构元数据
            captured_toolbars: captured_toolbars # 添加工具栏信息
          }
      
          UI.messagebox("插件 '#{script_name}' 已临时加载。\n\n注意：此加载仅在当前 SketchUp 会话中有效，重启后将恢复原状。")
      
        rescue LoadError => e
          UI.messagebox("临时加载插件 '#{script_name}' 失败: #{e.message}\n\n请检查 Ruby 控制台获取详细信息。")
          puts "临时加载 LoadError: #{e.message}\n#{e.backtrace.join("\n")}"
        rescue => e
          UI.messagebox("执行临时加载的插件 '#{script_name}' 时出错: #{e.message}\n\n请检查 Ruby 控制台获取详细信息。")
          puts "临时加载执行错误: #{e.message}\n#{e.backtrace.join("\n")}"
        ensure
          $LOAD_PATH.delete(box_path) if $LOAD_PATH.include?(box_path) #
        end
      
        if load_successful
          request_uninstallable_items(box_id) #
        end
      end

      # --- 修改：删除沙箱内未追踪的散装插件（增加移动到垃圾桶逻辑）---
      def delete_untracked_sandbox_plugin(data)
        script_path = data['script_path']
        box_id = data['box_id']
        unless script_path && box_id && File.exist?(script_path)
          UI.messagebox("错误：无法找到要删除的插件脚本。")
          return
        end
      
        script_name = File.basename(script_path)
        result = UI.messagebox("您确定要删除未启用的插件脚本 '#{script_name}' 吗？\n\n将同时尝试删除推断的关联文件夹（如果存在）。\n此操作无法撤销。", MB_YESNO)
        return if result == IDNO
      
        associated_folder_path = nil
        folder_source_info = "文件名推断"
      
        # --- 推断关联文件夹逻辑 ---
        if @temporary_plugin_data_cache && @temporary_plugin_data_cache.key?(script_path)
          cached_data = @temporary_plugin_data_cache[script_path]
          associated_folder_path = cached_data[:associated_folder_path] if cached_data
          folder_source_info = "临时加载数据" if associated_folder_path
          puts "信息：使用临时加载缓存推断关联文件夹。"
        end
        if associated_folder_path.nil?
          puts "信息：临时加载缓存未命中或无文件夹信息，执行实时推断..."
          plugin_entity = identify_single_root_plugin(script_path) #
          associated_folder_path = plugin_entity[:associated_folder_path] if plugin_entity
          folder_source_info = "实时推断" if associated_folder_path
        end
      
        # 2. 删除脚本文件
        script_deleted = false
        begin
          FileUtils.rm_f(script_path) #
          script_deleted = !File.exist?(script_path)
        rescue => e
          UI.messagebox("删除脚本文件 '#{script_name}' 失败: #{e.message}")
          request_uninstallable_items(box_id) #
          return
        end
      
        # 3. 如果脚本删除成功，尝试安全删除关联文件夹
        # 核心修改
        folder_deleted_status = :not_attempted # :success, :failed_final, :moved_to_trash, :not_found, :not_attempted
        trash_path = File.join(@config_manager.plugins_path, ".trash") #
        FileUtils.mkdir_p(trash_path) unless Dir.exist?(trash_path) #
      
        if script_deleted && associated_folder_path && Dir.exist?(associated_folder_path)
          begin
            FileUtils.rm_rf(associated_folder_path) #
            raise "Deletion failed silently" if Dir.exist?(associated_folder_path) # 确认删除
            folder_deleted_status = :success
          rescue
            # 删除失败，尝试移动到垃圾桶
            begin
              destination_in_trash = File.join(trash_path, "#{File.basename(associated_folder_path)}_#{Time.now.to_i}")
              FileUtils.mv(associated_folder_path, destination_in_trash) #
              folder_deleted_status = :moved_to_trash
              puts "信息：无法删除关联文件夹 '#{File.basename(associated_folder_path)}'，已移入垃圾桶。"
            rescue => move_to_trash_error
              # 连移动到垃圾桶都失败了
              puts "严重警告：无法删除也无法移动关联文件夹 '#{File.basename(associated_folder_path)}' 到垃圾桶: #{move_to_trash_error.message}"
              folder_deleted_status = :failed_final # 最终失败
            end
          end
        elsif script_deleted && associated_folder_path
           folder_deleted_status = :not_found
           puts "信息：推断的关联文件夹 '#{File.basename(associated_folder_path)}' (来源: #{folder_source_info}) 未找到。"
        end
      
        # 4. 反馈与刷新
        message = "插件脚本 '#{script_name}' 已成功删除。"
        case folder_deleted_status
        when :success
          message += "\n关联文件夹 '#{File.basename(associated_folder_path)}' (基于 #{folder_source_info}) 也已删除。"
        when :moved_to_trash
          message += "\n关联文件夹 '#{File.basename(associated_folder_path)}' (基于 #{folder_source_info}) 无法直接删除，已移至垃圾桶待清理。"
        when :failed_final
          message += "\n但关联文件夹 '#{File.basename(associated_folder_path)}' (基于 #{folder_source_info}) 删除失败且无法移至垃圾桶（可能被占用）。"
        when :not_attempted # 只有脚本，没有推断出文件夹
           message += "\n未找到明确的关联文件夹可供删除。"
        # when :not_found # 推断出文件夹但实际不存在，无需额外提示
        end
      
        # 清理临时缓存
        @temporary_plugin_data_cache.delete(script_path) if @temporary_plugin_data_cache && @temporary_plugin_data_cache.key?(script_path)
      
        UI.messagebox(message)
        request_uninstallable_items(box_id) #
      end

      # 处理高度折叠的统一方法
      def handle_vertical_collapse_toggle
        dialog = @dialog_manager.instance_variable_get(:@dialog)
        return unless dialog && dialog.visible?
  
        current_width, current_height = dialog.get_size
  
        # --- 重新计算目标折叠高度 (加入缩放比例) ---
        # 1. 获取基础设置 (包括缩放比例)
        settings = @config_manager.load_settings
        scale_str = settings[:uiScale] || '100%'
        scale_factor = scale_str.to_s.gsub('%', '').to_f / 100.0
        su_version_major = Sketchup.version.to_i
  
        # 2. 计算基准目标高度 (根据 SU 版本)
        base_target_height = su_version_major >= 24 ? 76 : 84
  
        # 3. 应用缩放比例
        scaled_target_height = (base_target_height * scale_factor).to_i
        # 实际设置尺寸时加一点边距
        target_set_height = scaled_target_height
  
        tolerance = 10 # 保持容差
  
        puts "青砚集: 处理垂直折叠切换。"
        puts "  - 当前高度: #{current_height}"
        puts "  - 目标基准高度(100%): #{base_target_height}"
        puts "  - UI缩放比例: #{scale_factor}"
        puts "  - 缩放后目标高度: #{scaled_target_height}"
        puts "  - 容差: #{tolerance}"
        puts "  - 保存的原始高度: #{@original_dialog_height.inspect}"
  
        # --- 核心判断逻辑 (使用 scaled_target_height) ---
        is_currently_expanded = current_height > (scaled_target_height + tolerance)
  
        if is_currently_expanded
          # 情况一：执行折叠
          puts "  -> 判定为展开状态，执行折叠..."
  
          # 保护 @original_dialog_height (使用 scaled_target_height 判断)
          if @original_dialog_height.nil? || current_height > (scaled_target_height * 2)
             puts "     - 保存当前高度 #{current_height} 为原始高度。"
             @original_dialog_height = current_height
          else
             puts "     - 当前高度 #{current_height} 不够大，疑似处于中间状态或折叠状态，不更新原始高度。"
          end
  
          # 执行折叠 (使用 target_set_height)
          dialog.set_size(current_width, target_set_height)
  
        else
          # 情况二：执行展开
          puts "  -> 判定为折叠状态，执行展开..."
  
          # 检查并恢复原始高度 (使用 scaled_target_height 判断)
          if @original_dialog_height && @original_dialog_height > (scaled_target_height + tolerance)
            puts "     - 恢复到原始高度: #{@original_dialog_height}"
            dialog.set_size(current_width, @original_dialog_height)
          else
            # 备选方案 (计算默认高度时也应用缩放比例)
            base_default_height = 700 # 基准默认高度
            default_expand_height = (base_default_height * scale_factor).to_i
  
             if @original_dialog_height.nil?
               puts "     - 警告: 未找到有效的原始高度，尝试展开到默认高度 #{default_expand_height}。"
               dialog.set_size(current_width, default_expand_height)
               @original_dialog_height = default_expand_height
             else
               puts "     - 警告: 保存的原始高度 (#{@original_dialog_height}) 无效或过小，尝试展开到默认高度 #{default_expand_height}。"
               dialog.set_size(current_width, default_expand_height)
               @original_dialog_height = default_expand_height
             end
          end
        end
      end

      # 新增：处理在外部浏览器打开链接的回调
      def open_url(url)
        # 简单的安全检查，防止打开本地文件等
        if url && (url.start_with?('http://') || url.start_with?('https://'))
          UI.openURL(url)
        else
          puts "青砚集: 拒绝打开无效或不安全的 URL: #{url}"
        end
      end

      # [API 1] 资产系统：提供纳管工具栏名称与图标数据的映射 (供外部本地插件通过总开关调用)
      def get_all_managed_toolbars_map
        result_map = {}
        cache = @config_manager.load_cached_plugins_info 
        
        cache.each do |script_sym, data|
          script_name_str = (data[:loader_script_name] || script_sym).to_s
          next if script_name_str == 'InkStone_Manager.rb' || script_name_str == '!_ink_start_helper.rb'

          # 优先级 A：使用全新原子化快照数据 (仅输出 :icons)
          if data[:toolbars_atomic] && !data[:toolbars_atomic].empty?
            data[:toolbars_atomic].each do |tb|
              tb_name = tb[:name] || tb["name"]
              raw_icons = tb[:icons] || tb["icons"] || []
              
              # 仅提取原始数据，绝不覆盖 tooltip，保证 unique_id 的纯洁性
              icons_array = raw_icons.map do |icon|
                {
                  unique_id: icon[:unique_id] || icon["unique_id"],
                  tooltip: icon[:tooltip] || icon["tooltip"],
                  icon_data_uri: icon[:icon_data_uri] || icon["icon_data_uri"]
                }
              end
              
              result_map[tb_name.to_s] = {
                :script => script_name_str,
                :icons => icons_array
              }
            end
            
          # 优先级 B：老数据格式 (仅输出 :previews)
          elsif data[:toolbar_previews] && !data[:toolbar_previews].empty?
            data[:toolbar_previews].each do |tb_name, icons_uris|
              # 直接输出原生的 previews 数组，不做任何冗余转换
              result_map[tb_name.to_s] = {
                :script => script_name_str,
                :previews => icons_uris
              }
            end
          end
        end
        
        result_map
      end

      # [API 2] 逻辑系统：元数据注册表 (V4.1: 增加图标传递 + 兼容旧版来源)
      def get_all_plugins_registry
        registry = {}
        cache = @config_manager.load_cached_plugins_info # 获取 plugin_cache 表数据
        db = @config_manager.instance_variable_get(:@db)
        plugins_root = Sketchup.find_support_file('Plugins')
        return registry unless db
      
        # --- A. 建立内存插件名称映射表 ---
        memory_name_map = {}
        Sketchup.extensions.each do |ext|
          begin
            ext_filename = File.basename(ext.path)
            memory_name_map[ext_filename] = ext.name
          rescue; end
        end
      
        # --- B. 合并所有可能的插件脚本来源 ---
        db_scripts = db.execute("SELECT loader_script_name FROM tracked_plugins").map { |r| r['loader_script_name'] }
        cache_scripts = cache.keys.map(&:to_s)
        all_scripts = (db_scripts + cache_scripts).uniq
      
        # --- C. 遍历全量列表构建注册表 ---
        all_scripts.each do |script_name|
          # 排除青砚集自身与前置助手
          next if script_name == 'InkStone_Manager.rb' || script_name == '!_ink_start_helper.rb'

          clean_name = script_name.chomp('!')
          cached_data = cache[script_name.to_sym] || {}
          
          # 1. 状态判定
          is_physically_enabled = File.exist?(File.join(plugins_root, script_name)) && !script_name.end_with?('!')
          current_status = is_physically_enabled ? "enabled" : "disabled"
      
          # 2. 名称获取策略
          display_name = nil
          if is_physically_enabled
            display_name = memory_name_map[script_name]
          end
      
          if display_name.nil? || display_name.strip.empty?
            display_name = cached_data[:name] || clean_name.sub(/\.[^.]+\z/, '')
          end
      
          # 完全抛弃 db_row 对工具栏和菜单的污染
          tbs = cached_data[:toolbars] || cached_data[:captured_toolbars] || []
          menus = cached_data[:menu_commands] || []
          plugin_icon = cached_data[:icon] || cached_data["icon"] || ""

          db_row = db.get_first_row("SELECT id FROM tracked_plugins WHERE loader_script_name = ?", script_name)

          registry[script_name] = {
            :name => display_name,
            :loader_script_name => script_name,
            :menu_commands => menus,
            :toolbars => tbs,
            :status => current_status,
            :source => db_row ? "Tracked" : "Loose", 
            :icon => plugin_icon
          }
        end
        registry
      end

      # [API 3] 动作系统：基于脚本名的原子化加载
      def load_plugin_by_script(loader_script_name)
        puts "InkManager API: 收到加载请求 -> '#{loader_script_name}'"
        
        # 路径识别逻辑
        plugins_root = Sketchup.find_support_file('Plugins')
        target_path = File.join(plugins_root, loader_script_name)
        unless File.exist?(target_path)
          potential_path = "#{target_path}!"
          return false unless File.exist?(potential_path)
          target_path = potential_path
        end
      
        # 调用统一的加载并监控私有方法
        _load_and_monitor_toolbars(target_path, loader_script_name)
      end
      
      # [API OLD] 外部请求加载 (工具栏触发)
      def load_plugin_by_toolbar(toolbar_name)
        puts "=================================================="
        puts "InkManager API: 收到加载请求 -> '#{toolbar_name}'"
      
        toolbar_map = get_all_managed_toolbars_map
        mapping = toolbar_map[toolbar_name]
      
        unless mapping
          puts "  -> 未找到归属插件。"
          return false
        end
      
        loader_script_name = mapping[:script]
        
        # 路径识别
        plugins_root = Sketchup.find_support_file('Plugins')
        target_path = File.join(plugins_root, loader_script_name)
        target_path = "#{target_path}!" unless File.exist?(target_path)
      
        unless File.exist?(target_path)
          puts "  -> 错误: 文件丢失: #{target_path}"
          return false
        end
      
        # 调用统一的加载并监控私有方法
        _load_and_monitor_toolbars(target_path, loader_script_name)
      end

      # --- 修改：将插件加入探测队列 (V5: 支持检测模式, 增加静默支持) ---
      def schedule_plugins_for_detection(script_paths, mode: 'normal', suppress_prompt: false)
        return unless script_paths && !script_paths.empty?
        
        plugins_root = Sketchup.find_support_file('Plugins')
        items_to_schedule = []
        
        # 获取依赖关系表
        dependencies_map = @config_manager.get_custom_plugin_dependencies
        
        processing_queue = script_paths.uniq
        processed_files = Set.new
        
        while !processing_queue.empty?
          path = processing_queue.shift
          next if processed_files.include?(path)
          processed_files.add(path)
          
          next unless File.exist?(path)
          
          filename = File.basename(path)
          loader_name = filename.chomp('!')
          basename_no_ext = File.basename(path, ".*").chomp('!')
          
          # 安全过滤
          if filename.include?('InkStone_Manager')
            next 
          end
          if PROTECTED_PLUGINS.key?(filename.chomp('!')) || PROTECTED_PLUGINS.key?(basename_no_ext + ".rb")
            next
          end
          
          # 自动检查并添加依赖 (测试模式也需要依赖，否则加载会失败)
          dep_script_name = dependencies_map[loader_name]
          if dep_script_name
            dep_path_enabled = File.join(plugins_root, dep_script_name)
            dep_path_disabled = "#{dep_path_enabled}!"
            
            target_dep_path = nil
            if File.exist?(dep_path_enabled)
              target_dep_path = dep_path_enabled
            elsif File.exist?(dep_path_disabled)
              target_dep_path = dep_path_disabled
            end
            
            if target_dep_path && !processed_files.include?(target_dep_path) && !processing_queue.include?(target_dep_path)
               processing_queue << target_dep_path
            end
          end
          
          # 构造待保存的数据项
          item_data = { 'mode' => mode }
          
          if !path.end_with?('!')
            # 启用状态 -> 标记 enabled 并立即物理禁用
            disabled_path = "#{path}!"
            begin
              File.rename(path, disabled_path)
              item_data['name'] = File.basename(disabled_path)
              item_data['state'] = 'enabled'
              items_to_schedule << item_data
            rescue => e
              puts "青砚集: 无法禁用插件 #{path}: #{e.message}"
            end
          else
            # 禁用状态 -> 标记 disabled
            item_data['name'] = filename
            item_data['state'] = 'disabled'
            items_to_schedule << item_data
          end
        end
        
        if items_to_schedule.empty?
          # 如果开启了静默模式，连这个无插件的提示也静默掉
          UI.messagebox("没有有效的插件需要处理。") unless suppress_prompt
          return
        end
        
        # 2. 读取现有列表并合并
        current_list = @config_manager.get_pending_detection_list || []
        existing_names = current_list.map { |i| i.is_a?(Hash) ? i['name'] : i }
        
        items_to_schedule.each do |item|
          unless existing_names.include?(item['name'])
            current_list << item
          end
        end
        
        # 3. 保存
        @config_manager.save_pending_detection_list(current_list)
        @config_manager.reset_accumulated_success_count
        
        # 4. 提示 (如果不是静默模式的话)
        unless suppress_prompt
          added_count = items_to_schedule.length
          total_count = current_list.length
          
          action_name = mode == 'test' ? "加载测试" : "信息检测"
          
          msg = "成功添加 #{added_count} 个插件到队列.\n(会自动包含管理的依赖插件,无需重复添加)"
                
          msg += "\n\n当前队列共有 #{total_count} 个任务.\n\n请 - 重启 SketchUp - 以开始进行流程."
          
          UI.messagebox(msg)
        end

        # 确保后台面板的数据状态被刷新
        request_unified_plugin_view if @uninstaller_dialog&.is_visible?
      end

      # 新增：从待检测队列中移除单项
      def remove_from_detection_queue(name)
        list = @config_manager.get_pending_detection_list || []
        item_to_remove = list.find { |i| (i.is_a?(Hash) ? i['name'] : i) == name }
        return unless item_to_remove

        _restore_plugin_state_from_queue(item_to_remove)

        list.delete(item_to_remove)
        @config_manager.save_pending_detection_list(list)
        request_unified_plugin_view if @uninstaller_dialog&.is_visible?
      end

      # 新增：清空整个待检测队列
      def clear_detection_queue
        list = @config_manager.get_pending_detection_list || []
        list.each do |item|
          _restore_plugin_state_from_queue(item)
        end
        @config_manager.clear_pending_detection_list
        request_unified_plugin_view if @uninstaller_dialog&.is_visible?
      end

      # 新增：内部辅助，根据队列记录物理恢复文件状态
      def _restore_plugin_state_from_queue(item)
        name = item.is_a?(Hash) ? item['name'] : item
        target_state = item.is_a?(Hash) ? item['state'] : 'enabled'

        # 如果它的目标状态是 enabled，说明它是被我们强行改成 .rb! 的，必须恢复
        if target_state == 'enabled' && name.end_with?('!')
          plugins_root = Sketchup.find_support_file('Plugins')
          disabled_path = File.join(plugins_root, name)
          enabled_path = File.join(plugins_root, name.chomp('!'))
          if File.exist?(disabled_path)
            begin
              File.rename(disabled_path, enabled_path)
            rescue => e
              puts "青砚集: 取消排队，但恢复插件状态失败: #{e.message}"
            end
          end
        end
      end

      def start_detection_radar
        # 0. 检查是否需要探测
        pending_list = @config_manager.get_pending_detection_list
        return if pending_list.nil? || pending_list.empty?
      
        # 1. 显示界面
        show_detection_progress(0, 0, "正在分析加载环境...", state: :preparing)
      
        # 2. 锁定最后一名队员
        plugins_path = Sketchup.find_support_file('Plugins')
        all_scripts = Dir.glob(File.join(plugins_path, "*.{rb,rbe,rbs}")).reject { |f| f.end_with?('!') }
        last_script_full_path = all_scripts.sort.last
        
        if last_script_full_path.nil?
          process_pending_detections
          return
        end
      
        last_script_name = File.basename(last_script_full_path)
        
        # --- 核心修复点 ---
        attempts_after_load = 0
        radar_timer_id = nil # 1. 先初始化变量
        
        # 2. 将计时器 ID 赋值给变量
        radar_timer_id = UI.start_timer(0.5, true) do
          # 检查是否加载
          is_loaded = $LOADED_FEATURES.any? { |path| path.include?(last_script_name) }
          
          if is_loaded
            attempts_after_load += 1
            show_detection_progress(0, 0, "等待系统稳定中...", state: :preparing)
            
            if attempts_after_load >= 3
              # 3. 使用变量名来停止计时器，而不是用 block 参数
              UI.stop_timer(radar_timer_id) if radar_timer_id
              puts "[雷达] 环境已就绪，启动检测流程。"
              process_pending_detections
            end
          else
            show_detection_progress(0, 0, last_script_name, state: :preparing)
          end
        end
      end

      def show_detection_progress(current, total, plugin_name, state: :running)
        unless @prog_dialog && @prog_dialog.visible?
          @prog_dialog = UI::HtmlDialog.new({
            :dialog_title => "青砚集 - 插件雷达探测中",
            :preferences_key => "com.inkstone.progress",
            :scrollable => false, :resizable => false,
            :width => 380, :height => 170,
            :style => UI::HtmlDialog::STYLE_UTILITY
          })
      
          html = <<-HTML
            <style>
              body { font-family: 'Microsoft YaHei', sans-serif; background: #2c2c2c; color: #eee; padding: 20px; overflow: hidden; margin: 0; }
              .bar-bg { background: #444; height: 10px; border-radius: 5px; margin: 15px 0; position: relative; }
              .bar-fill { background: #00a8ff; height: 100%; width: 0%; border-radius: 5px; transition: width 0.4s ease; box-shadow: 0 0 8px #00a8ff; }
              .info { font-size: 13px; display: flex; justify-content: space-between; align-items: center; }
              .name { font-size: 11px; color: #aaa; margin-top: 8px; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
              #main_view { display: block; }
              #result_view { display: none; text-align: center; }
              .btn { background: #00a8ff; color: white; border: none; padding: 8px 25px; border-radius: 3px; cursor: pointer; margin-top: 15px; font-size: 13px; font-weight: bold; }
              .btn:hover { background: #0097e6; box-shadow: 0 0 10px rgba(0,168,255,0.5); }
            </style>
            
            <div id="main_view">
              <div class="info"><span id="state_title">探测进度...</span><span id="pct">0%</span></div>
              <div class="bar-bg"><div id="fill" class="bar-fill"></div></div>
              <div class="info"><span id="num">0/0</span><span>请勿操作 SketchUp</span></div>
              <div id="pname" class="name">初始化中...</div>
            </div>
      
            <div id="result_view">
              <div style="font-size: 15px; color: #00ff88; margin-bottom: 10px;">✔ 探测任务已完成</div>
              <div id="summary" style="font-size: 12px; color: #ccc; line-height: 1.6;"></div>
              <button class="btn" onclick="sketchup.close_prog()">确定</button>
            </div>
      
            <script>
              function up(c, t, n, state) {
                if (state === 'preparing') {
                  document.getElementById('state_title').innerText = '环境准备中...';
                  document.getElementById('pname').innerText = '等待加载完毕: ' + n;
                  return;
                }
                if (state === 'done') {
                  document.getElementById('main_view').style.display = 'none';
                  document.getElementById('result_view').style.display = 'block';
                  // 修复：使用 innerHTML 渲染 HTML 标签
                  document.getElementById('summary').innerHTML = n; 
                  return;
                }
                document.getElementById('state_title').innerText = '探测进度...';
                let p = (t > 0) ? Math.round((c/t)*100) : 0;
                document.getElementById('pct').innerText = p + '%';
                document.getElementById('fill').style.width = p + '%';
                document.getElementById('num').innerText = c + '/' + t;
                document.getElementById('pname').innerText = '当前: ' + n;
              }
            </script>
          HTML
      
          @prog_dialog.set_html(html)
      
          # --- 关键修复：注册名为 close_prog 的回调 ---
          @prog_dialog.add_action_callback("close_prog") { |action_context|
            @prog_dialog.close
            @prog_dialog = nil # 彻底释放引用
          }
      
          @prog_dialog.center
          @prog_dialog.show
        end
      
        update_ui_safe(current, total, plugin_name, state)
      end
      
      def update_ui_safe(c, t, n, state)
        return unless @prog_dialog && @prog_dialog.visible?
        safe_name = n.to_s.gsub("'", "\\\\'")
        @prog_dialog.execute_script("up(#{c}, #{t}, '#{safe_name}', '#{state}')")
      end

      # 批量队列处理中枢
      def process_pending_detections
        pending_list = @config_manager.get_pending_detection_list
        return if pending_list.empty?
      
        plugins_root = Sketchup.find_support_file('Plugins')

        # --- 0. 前置拦截器保活 ---
        catcher_filename = "!_ink_start_helper.rb"
        catcher_disabled = "!_ink_start_helper.rb!"
        
        catcher_item = pending_list.find do |item|
          name = item.is_a?(Hash) ? item['name'] : item
          name == catcher_filename || name == catcher_disabled
        end

        if catcher_item
          pending_list.reject! { |item| item == catcher_item }
          @config_manager.save_pending_detection_list(pending_list)
          
          disabled_path = File.join(plugins_root, catcher_disabled)
          enabled_path = File.join(plugins_root, catcher_filename)
          
          File.rename(disabled_path, enabled_path) if File.exist?(disabled_path)
          
          if File.exist?(enabled_path)
            begin
              Sketchup.require(enabled_path)
            rescue => e
              puts "[青砚集] 前置拦截器加载失败: #{e.message}"
            end
          end
        end

        # --- 1. 崩溃标记处理 ---
        last_crashed = @config_manager.get_crash_marker
        skipped_plugin_name = nil
        if last_crashed
          skipped_plugin_name = last_crashed
          pending_list.reject! { |item| (item.is_a?(Hash) ? item['name'] : item) == last_crashed }
          @config_manager.save_pending_detection_list(pending_list)
          @config_manager.set_crash_marker(nil)
        end
        return if pending_list.empty? && !skipped_plugin_name
      
        # --- 2. 参数初始化 ---
        sorted_queue = pending_list.sort_by { |item| (item.is_a?(Hash) ? item['name'] : item).downcase }
        @total_to_detect = sorted_queue.size
        @already_detected = 0
      
        # --- 3. 递归队列处理器 ---
        do_process_next = lambda do
          if sorted_queue.empty?
            finalize_process_pending([], skipped_plugin_name)
            return
          end
      
          item = sorted_queue.shift
          @already_detected += 1
          current_name = item.is_a?(Hash) ? item['name'] : item
          
          if item.is_a?(Hash)
            script_filename = item['name']
            target_state = item['state']
          else
            script_filename = item
            target_state = 'enabled'
          end
      
          show_detection_progress(@already_detected, @total_to_detect, current_name)
          Sketchup.status_text = "青砚集深度探测: #{current_name} (#{@already_detected}/#{@total_to_detect})"
          
          disabled_path = File.join(plugins_root, script_filename)
          loader_script_name = script_filename.chomp('!')
      
          @config_manager.set_crash_marker(script_filename)
      
          # ==== 构建与新探测核心完全对齐的标准负载 ====
          payload = {
            'script_path' => disabled_path,
            'loader_script_name' => loader_script_name, # 显式提供，防止解析偏差
            'is_batch_mode' => true,
            'target_state' => target_state             # 决定最后恢复成启用还是禁用
          }
      
          # ==== 呼叫统一探测核心 ====
          trigger_immediate_detection(payload) do |success, entity_data|
            @config_manager.set_crash_marker(nil)
            UI.start_timer(0.2, false) { do_process_next.call }
          end
        end
      
        do_process_next.call
      end
        
      def finalize_process_pending(cleanup_queue, skipped_plugin_name)
        # 1. 物理恢复
        cleanup_queue.each { |t| File.rename(t[:current], t[:target]) rescue nil if File.exist?(t[:current]) }
        
        @config_manager.clear_pending_detection_list
        count = @config_manager.get_accumulated_success_count || 0
        
        # 2. 构造结果 HTML 文案
        result_html = "成功探测并同步了 <b style='color:#00a8ff'>#{count}</b> 个插件的元数据。"
        if skipped_plugin_name
          result_html += "<br><br><span style='color:#ff4d4d; font-size:11px;'>⚠️ 已跳过崩溃项: #{skipped_plugin_name.sub('!', '')}</span>"
        end
      
        # 3. 更新现有界面为 :done 状态
        # 这里它会发现 @prog_dialog 还活着，于是直接调用 JS 切换视图
        show_detection_progress(100, 100, result_html, state: :done)
        
        @config_manager.reset_accumulated_success_count
        puts "[探测结束] 已显示结果界面"
      end

      # 修复方法：智能手动添加 (增加查重 + 自动展开)
      def add_plugin_to_collection_smart(data)
        # data = { script_path: "...", box_id: "...", loader_script_name: "..." }
        box_id = data['box_id']
        loader_script_name = data['loader_script_name']
        
        # 1. 尝试从数据库获取工具栏信息
        #    优先查 tracked_plugins (RBZ安装)，其次查 plugin_cache (散装/手动检测)
        toolbars = []
        icon_to_use = nil
        
        tracked_info = @config_manager.get_tracked_plugin_info_by_script(loader_script_name)
        if tracked_info
           toolbars = tracked_info[:toolbars] || []
           icon_to_use = tracked_info[:icon]
        else
           cache = @config_manager.load_cached_plugins_info
           if cache.key?(loader_script_name.to_sym)
             info = cache[loader_script_name.to_sym]
             toolbars = info[:toolbars] || info[:captured_toolbars] || []
             icon_to_use = info[:icon]
           end
        end

        # 2. 逻辑分流
        if !toolbars.empty?
          # --- 情况 A: 有工具栏记录 ---
          
          # [核心修复 3] 查重逻辑
          # 获取目标工具集当前的工具栏列表
          current_manifest = @config_manager.load_box_manifest(box_id)
          existing_toolbars = current_manifest[:toolbar_order] || []
          
          # 计算差异：有哪些是还没添加的
          toolbars_to_add = toolbars - existing_toolbars
          
          if toolbars_to_add.empty?
            # 如果没有新工具栏需要添加，说明全部已存在
            UI.messagebox(" #{loader_script_name} 的所有工具栏已存在于此工具集中")
            # 即使不添加，也展开一下让用户看到
            request_box_content(box_id, true, true)
            return
          end
          
          # 执行添加
          @config_manager.add_toolbars_to_box_order(box_id, toolbars_to_add)
          
          # 如果是新建的空工具集(通常没有图标)，顺便设置一下图标
          if current_manifest && !current_manifest[:custom_icon] && icon_to_use
             _set_box_icon_from_base64(box_id, icon_to_use)
          end
          
        else
          # --- 情况 B: 无工具栏记录 ---
          
          # 检查是否已存在快捷方式引用
          current_manifest = @config_manager.load_box_manifest(box_id)
          is_shortcut_duplicate = (current_manifest[:plugins] || []).any? do |p| 
             p.dig(:display_info, :loader_script_name) == loader_script_name 
          end

          if is_shortcut_duplicate
             UI.messagebox("无需重复添加：\n插件 '#{loader_script_name}' 的本体引用已存在于此工具集中。")
             request_box_content(box_id, true, true)
             return
          end

          result = UI.messagebox("未找到此插件的工具栏记录.\n\n这可能是一个没有工具栏的辅助插件,或者尚未进行 检测插件信息.\n\n是否以[ 引用插件 ] 的方式将其加入工具集？\n(仓库安装依赖插件时请选择 否)", MB_YESNO)
          
          if result == IDYES
             # 调用旧的创建快捷方式逻辑
             install_id = @config_manager.instance_variable_get(:@db).get_first_value("SELECT install_id FROM tracked_plugins WHERE loader_script_name = ?", loader_script_name)
             
             shortcut_data = {
               type: :root_shortcut,
               target_path: "#{loader_script_name}!", 
               display_info: { loader_script_name: loader_script_name },
               install_id: install_id
             }
             @config_manager.add_shortcut_to_collection(box_id, shortcut_data)
          else
             return # 用户取消，不刷新
          end
        end
        
        # 3. 刷新并自动展开
        # [核心修复 2] 这里的第三个参数 true 表示 expand_after_load
        request_box_content(box_id, true, true) 
        refresh_all_dialogs
      end
      
      # 修复方法：创建新工具集并添加 (优化命名优先级)
      def create_smart_collection_for_plugin(data)
        loader_script_name = data['loader_script_name']
        
        # 1. 准备数据源
        toolbars = []
        icon_to_use = nil
        plugin_name_candidate = nil
        
        # A. 尝试从数据库获取详细信息
        tracked_info = @config_manager.get_tracked_plugin_info_by_script(loader_script_name)
        cached_info = nil
        
        if tracked_info
           toolbars = tracked_info[:toolbars] || []
           icon_to_use = tracked_info[:icon]
           # 尝试从安装记录获取名称
           rec = @config_manager.get_install_record(tracked_info[:install_id]) if tracked_info[:install_id]
           plugin_name_candidate = rec[:name] if rec && rec[:name]
        else
           cache = @config_manager.load_cached_plugins_info
           if cache.key?(loader_script_name.to_sym)
             cached_info = cache[loader_script_name.to_sym]
             toolbars = cached_info[:toolbars] || cached_info[:captured_toolbars] || []
             icon_to_use = cached_info[:icon]
             plugin_name_candidate = cached_info[:name] if cached_info[:name]
           end
        end

        # [核心修复 1] 确定最终名称，严格遵循优先级
        # 优先级: 
        # 1. 内存中 Extension 对象的名称 (最准确，因为可能已加载)
        # 2. 数据库/缓存中的插件名称 (plugin_name_candidate)
        # 3. 第一个工具栏的名称 (toolbars.first)
        # 4. .rb 文件名 (File.basename)
        
        final_name = nil
        
        # 检查 1: 内存 (Extension)
        # 即使插件现在未启用，如果之前加载过，Extension对象可能还在。
        # 或者我们假设它是已加载的，直接查找。
        ext = Sketchup.extensions.find { |e| 
           path = e.instance_variable_get(:@extension_path)
           path && File.basename(path) == loader_script_name
        }
        if ext && ext.name && !ext.name.empty?
           final_name = ext.name
           puts "青砚集: 命名 - 使用内存 Extension 名称: #{final_name}"
        end
        
        # 检查 2: 数据库名称
        if final_name.nil? && plugin_name_candidate && !plugin_name_candidate.empty?
           final_name = plugin_name_candidate
           puts "青砚集: 命名 - 使用数据库记录名称: #{final_name}"
        end
        
        # 检查 3: 第一个工具栏名称
        if final_name.nil? && !toolbars.empty?
           final_name = toolbars.first
           puts "青砚集: 命名 - 使用第一个工具栏名称: #{final_name}"
        end
        
        # 检查 4: 文件名 (兜底)
        if final_name.nil?
           final_name = File.basename(loader_script_name, '.*').gsub(/[_]/, ' ').split.map(&:capitalize).join(' ')
           puts "青砚集: 命名 - 使用文件名兜底: #{final_name}"
        end
        
        # 2. 创建工具集
        active_tab_id = @last_known_active_tab_id || 'default'
        new_box_id = @config_manager.create_collection(final_name, active_tab_id)
        
        if new_box_id
          # 3. 复用上面的添加逻辑 (它会处理工具栏添加、图标设置等)
          add_payload = { 
            'box_id' => new_box_id, 
            'loader_script_name' => loader_script_name 
          }
          # 调用添加逻辑
          add_plugin_to_collection_smart(add_payload)
          
          # 4. 再次确保图标被设置 (如果 add_plugin_to_collection_smart 里的逻辑没触发，比如走了分支B)
          if icon_to_use
             current_manifest = @config_manager.load_box_manifest(new_box_id)
             if current_manifest && !current_manifest[:custom_icon]
                _set_box_icon_from_base64(new_box_id, icon_to_use)
             end
          end
          
          # 5. 强制刷新并展开
          request_box_content(new_box_id, true, true)
        end
      end

      def set_plugin_dependency(target, dep)
        @config_manager.set_plugin_dependency(target, dep)
        # 刷新视图以确保数据同步
        request_unified_plugin_view
      end

      # 辅助方法：检查脚本是否已在内存中
      def is_plugin_loaded_in_memory?(loader_name)
        return false unless loader_name
        # 移除禁用标记进行匹配
        base_name = loader_name.chomp('!')
        # 检查 Ruby 全局加载列表
        $LOADED_FEATURES.any? { |path| path.end_with?("/#{base_name}") || path == base_name }
      end

      # 提取自上一次清空以来新增的所有菜单命令路径
      def extract_newly_added_menus
        return [] unless defined?(MenuPathTracker)
        
        # 从 MenuPathTracker 提取所有记录的路径
        # 并过滤掉可能的重复项
        paths = MenuPathTracker.menu_tree.map { |item| item[:path] }.compact.uniq
        
        # 清空追踪器，为下一次检测做准备
        # MenuPathTracker.menu_tree.clear 
        
        paths
      end
      
      # ============================================================================
      # 终极通用探测核心 (支持独立依赖恢复、双模式工具栏控制与目标后缀落实)
      # ============================================================================
      def trigger_immediate_detection(payload, &on_complete)
        rbz_path = payload['rbz_path']
        script_path = payload['script_path']
        loader_name = payload['loader_script_name'] || File.basename(script_path.to_s).chomp('!')
        # 如果前端未指定 target_state，自动根据原始后缀推断状态
        target_state = payload['target_state']
        if target_state.nil? && script_path
          target_state = script_path.to_s.end_with?('!') ? 'disabled' : 'enabled'
        end
        is_batch_mode = payload['is_batch_mode'] == true
        
        # 补回 filename 定义
        filename = script_path ? File.basename(script_path.to_s) : loader_name
        is_rbz_install_mode = !rbz_path.nil? 
      
        if !is_rbz_install_mode && (!script_path || !File.exist?(script_path))
          on_complete.call(false, nil) if on_complete
          return
        end
      
        # --- STAGE 0: 初始化与内存检查 ---
        plugins_root = Sketchup.find_support_file('Plugins')
        dep_map = @config_manager.get_custom_plugin_dependencies
        dep_script_name = dep_map[loader_name]
        restore_queue = [] # 专用于依赖恢复的队列
        
        # --- STAGE 1: 前置重命名 (如果是普通队列/单文件检测) ---
        real_target_path = nil
        if script_path
          is_disabled = script_path.end_with?('!')
          real_target_path = is_disabled ? script_path.chomp('!') : script_path
          File.rename(script_path, real_target_path) if is_disabled
        end
      
        # --- 处理依赖插件 (包含独立的恢复机制) ---
        dep_path_to_require = nil
        if dep_script_name
          dep_info = _resolve_root_script_path(dep_script_name)
          if dep_info
            raw_dep_path, dep_is_enabled = dep_info
            if !dep_is_enabled
              # 临时启用依赖
              temp_dep_path = raw_dep_path.chomp('!')
              File.rename(raw_dep_path, temp_dep_path)
              # 将依赖塞入独立恢复队列 (完全不受当前插件 target_state 影响)
              restore_queue << { current: temp_dep_path, original: raw_dep_path }
              dep_path_to_require = temp_dep_path
            else
              dep_path_to_require = raw_dep_path
            end
          end
        end
      
        InkStone::PluginsManager::MenuTracker.init_hooks
        InkStone::PluginsManager::MenuTracker.is_active = true
      
        # --- STAGE Final: 安全收尾与后缀落实 ---
        finish_process = lambda do |success, entity_data = nil|
          UI.start_timer(0.5, false) do
            # 1. 独立恢复依赖状态 (无论是恢复回 ! 还是什么，都保持之前原样)
            restore_queue.each do |item|
              File.rename(item[:current], item[:original]) rescue nil if File.exist?(item[:current])
            end
            
            # 2. 强制落实主插件后缀状态
            begin
              base_name = File.basename(loader_name, '.*')
              actual_extracted_file = Dir.glob(File.join(plugins_root, "#{base_name}.{rb,rbs,rbe}")).first
              
              if actual_extracted_file
                actual_name = File.basename(actual_extracted_file)
                enabled_path = File.join(plugins_root, actual_name)
                disabled_path = "#{enabled_path}!"
                
                if target_state == 'disabled'
                  if File.exist?(enabled_path)
                    FileUtils.rm_f(disabled_path) if File.exist?(disabled_path)
                    File.rename(enabled_path, disabled_path)
                  end
                elsif target_state == 'enabled'
                  if File.exist?(disabled_path)
                    FileUtils.rm_f(enabled_path) if File.exist?(enabled_path)
                    File.rename(disabled_path, enabled_path)
                  end
                end
              end
            rescue => e
              puts "[探测恢复] 状态应用重命名失败: #{e.message}"
            end

            # 3. 刷新 UI
            request_unified_plugin_view if !is_rbz_install_mode && defined?(request_unified_plugin_view)
            on_complete.call(success, entity_data) if on_complete
          end
        end
      
        begin
          if dep_path_to_require
            puts "[探测] 正在加载环境依赖: #{File.basename(dep_path_to_require)}"
            Sketchup.require(dep_path_to_require)
          end
      
          # --- STAGE 2: 获取加载前快照 ---
          pre_load_menus = InkStone::PluginsManager::MenuTracker.menu_tree.select { |m| m[:type] == :item }.map { |m| m[:path] }.uniq
          pre_load_toolbars = []
          ObjectSpace.each_object(UI::Toolbar) { |t| pre_load_toolbars << t.name }
          pre_load_toolbars.concat(::InkStone::ToolbarCatcher.captured_toolbars.keys) if defined?(::InkStone::ToolbarCatcher)
          pre_load_toolbars.uniq!
          
          pre_load_commands = @toolbar_sandbox.capture_current_commands
          pre_load_cmd_keys = pre_load_commands.keys.to_set
          pre_load_exts_ids = Sketchup.extensions.to_a.map(&:object_id).to_set
      
          # --- STAGE 3: 执行加载/原生安装 ---
          if is_rbz_install_mode
            puts "[探测] 正在执行原生安装包裹: #{rbz_path}..."
            # 原生安装，并自动触发加载
            Sketchup.install_from_archive(rbz_path, false)
          else
            puts "[探测] 正在加载扫描目标: #{loader_name}..."
            Sketchup.require(real_target_path)
          end
      
          # --- STAGE 4: 轮询与精准提取 ---
          attempts = 0
          # 智能识别后缀，免疫大小写与格式干扰
          pure_loader_name = File.basename(loader_name, '.*')
          is_long_load = LONG_LOAD_PLUGINS.any? { |p| File.basename(p, '.*').casecmp?(pure_loader_name) }
          
          # 严格判定是否启用极速模式
          # 开启极速模式条件：是批量检测 且 不是RBZ安装包 且 不在慢速白名单中
          is_fast_mode = is_batch_mode && !is_rbz_install_mode && !is_long_load
          max_attempts = is_fast_mode ? 1 : 12 
          toolbar_found_at = nil
      
          finalize_detection = lambda do
            post_load_commands = @toolbar_sandbox.capture_current_commands
            current_exts = Sketchup.extensions.to_a
            
            current_toolbars = []
            ObjectSpace.each_object(UI::Toolbar) { |t| current_toolbars << t.name }
            current_toolbars.concat(::InkStone::ToolbarCatcher.captured_toolbars.keys) if defined?(::InkStone::ToolbarCatcher)
            current_toolbars.uniq!
            
            new_toolbars_list = (current_toolbars - pre_load_toolbars).uniq
            new_cmds_list = []
            post_load_commands.each { |id, d| new_cmds_list << d unless pre_load_cmd_keys.include?(id) }
      
            toolbars_atomic_map = {}
            new_cmds_list.each do |cmd_data|
              tb_name = cmd_data[:toolbar_name] || "Other Tools"
              icon_base64 = @toolbar_sandbox.get_icon_data_uri(cmd_data[:command])
              
              sanitized_tooltip = cmd_data[:command].tooltip ? cmd_data[:command].tooltip.to_s.encode('UTF-8', invalid: :replace, undef: :replace, replace: '').strip : ""
              sanitized_menu = cmd_data[:command].menu_text ? cmd_data[:command].menu_text.to_s.encode('UTF-8', invalid: :replace, undef: :replace, replace: '').strip : ""
              display_tooltip = !sanitized_tooltip.empty? ? sanitized_tooltip : (!sanitized_menu.empty? ? sanitized_menu : "无法获取名称")
              
              toolbars_atomic_map[tb_name] ||= { "name" => tb_name, "icons" => [] }
              toolbars_atomic_map[tb_name]["icons"] << {
                "unique_id" => cmd_data[:unique_id],
                "tooltip" => display_tooltip,
                "icon_data_uri" => icon_base64
              }
            end
            
            # --- 两套完美隔离的工具栏显隐逻辑 ---
            ObjectSpace.each_object(UI::Toolbar) do |t|
              if new_toolbars_list.include?(t.name)
                if target_state == 'disabled'
                  # 无论什么模式，如果最终要禁用，全隐藏
                  t.hide if t.visible?
                else
                  if is_rbz_install_mode
                    # 模式 1: RBZ安装，因为它是最终启用，新玩具直接展示
                    t.show
                  else
                    # 模式 2: rb!文件/队列检测，继承原状
                    t.get_last_state == 0 ? t.hide : t.show 
                  end
                end
              end
            end
      
            current_menus = InkStone::PluginsManager::MenuTracker.menu_tree.select { |m| m[:type] == :item }.map { |m| m[:path] }.uniq
            final_menu_commands = (current_menus - pre_load_menus).uniq
            InkStone::PluginsManager::MenuTracker.is_active = false
            
            pure_name = File.basename(loader_name, '.*')
            new_ext_obj = current_exts.find { |e| !pre_load_exts_ids.include?(e.object_id) }
            associated_folder_name = _find_associated_folder(pure_name, plugins_root, new_ext_obj)
            
            main_plugin_icon = ""
            new_toolbars_list.each do |tb_name|
              if toolbars_atomic_map.key?(tb_name) && !toolbars_atomic_map[tb_name]["icons"].empty?
                valid_icon = toolbars_atomic_map[tb_name]["icons"].find { |i| i["icon_data_uri"] && i["icon_data_uri"].start_with?("data:image") }
                if valid_icon
                  main_plugin_icon = valid_icon["icon_data_uri"]
                  break 
                end
              end
            end
      
            final_entity = {
              "associated_folder" => associated_folder_name,
              "author" => new_ext_obj ? (new_ext_obj.creator || "Unknown") : "Unknown",
              "description" => new_ext_obj ? (new_ext_obj.description || "") : "",
              "icon" => main_plugin_icon,
              "loader_script_name" => loader_name,
              "name" => new_ext_obj ? new_ext_obj.name : pure_name.upcase,
              "toolbars_atomic" => toolbars_atomic_map.values,
              "toolbars" => new_toolbars_list,
              "menu_commands" => final_menu_commands,
              "version" => new_ext_obj ? new_ext_obj.version : "1.0.0",
              "last_scan" => Time.now.to_i
            }
      
            full_cache = @config_manager.load_cached_plugins_info
            full_cache[loader_name.to_sym] = final_entity
            @config_manager.save_cached_plugins_info(full_cache)
            
            if @config_manager.is_plugin_tracked?(loader_name)
              @config_manager.update_tracked_plugin_metadata(loader_name, new_toolbars_list, main_plugin_icon, final_menu_commands)
            end
            
            # 只有批量检测队列（待检测列表）才需要执行移除与计数
            @config_manager.mark_plugin_detection_success(filename) if is_batch_mode
      
            finish_process.call(true, final_entity)
          end
      
          timer_id = UI.start_timer(0.5, true) do
            attempts += 1
            current_tbs = []
            ObjectSpace.each_object(UI::Toolbar) { |t| current_tbs << t.name }
            current_tbs.concat(::InkStone::ToolbarCatcher.captured_toolbars.keys) if defined?(::InkStone::ToolbarCatcher)
            current_tbs.uniq!
            
            has_new = !(current_tbs - pre_load_toolbars).empty?
            
            # 双轨制轮询结算逻辑
            if is_fast_mode
              # 极速模式 (批量)：无论是否抓到，1 次（0.5秒）立刻结算，绝不给缓冲时间
              if has_new || attempts >= max_attempts
                UI.stop_timer(timer_id)
                finalize_detection.call
              end
            else
              # 慢速模式 (安装/单测/长时名单)：抓到新工具栏后给 3 个周期缓冲，或达到上限 12 次结算
              toolbar_found_at = attempts if has_new && toolbar_found_at.nil?
              
              if (toolbar_found_at && (attempts - toolbar_found_at >= 3)) || attempts >= max_attempts
                UI.stop_timer(timer_id)
                finalize_detection.call
              end
            end
          end
      
        rescue => e
          puts "[探测错误] #{e.message}"
          InkStone::PluginsManager::MenuTracker.is_active = false
          finish_process.call(false, nil)
        end
      end

      # --- 处理前端发送的自定义命令名称请求 ---
      def set_custom_command_name(data)
        unique_id = data['unique_id']
        custom_name = data['custom_name']
        box_id = data['box_id'] # 用于清空缓存
        
        success = @config_manager.save_custom_tooltip(unique_id, custom_name)
        
        if success && box_id
          # 清除该 box 的会话缓存，强制下次展开或局部刷新时重新拉取最新名称
          @session_toolbars_cache.delete(box_id)
        end
        
        success
      end

      private

      # 编码为 InkToolbar 标准高亮 ID 格式
      def encode_for_ink(unique_id)
        uid_str = unique_id.to_s
        if uid_str.include?(':::|:::')
          uid_str.gsub(':::|:::', ':::')
        else
          uid_str.sub(/^INK_/, '')
        end
      end

      # 将 InkToolbar 标准 ID 映射回前端可能使用的两种格式
      def decode_from_ink(ink_uid)
        uid_str = ink_uid.to_s
        return [] if uid_str.empty?

        [
          uid_str.gsub(':::', ':::|:::'),
          "INK_#{uid_str}"
        ]
      end

      def _fetch_all_ink_toolbars_for_ui
        results = []
        return results unless defined?(::InkToolbar::API)

        begin
          list = ::InkToolbar::API.get_all_workflows
          return results if list.nil? || list.empty?

          list.each do |wf|
            wf_type = wf[:type] || wf['type']
            wf_type_sym = wf_type.to_s.to_sym

            wf_name = wf[:name] || wf['name']
            next unless wf_name

            details = ::InkToolbar::API.get_workflow_details(wf_name)
            next unless details

            icons = []
            commands = details[:commands] || details['commands'] || []

            commands.each do |cmd|
              cmd_type = cmd[:type] || cmd['type']
              next if cmd_type == 'separator'

              cmd_icon_base64 = cmd[:icon_base64] || cmd['icon_base64']
              cmd_name = cmd[:name] || cmd['name']
              cmd_id = cmd[:id] || cmd['id']

              icon_uri = cmd_icon_base64
              if icon_uri && !icon_uri.start_with?('data:')
                icon_uri = "data:image/png;base64,#{icon_uri}"
              end

              unique_id = "INK_#{cmd_id}"

              icons << {
                icon_data_uri: icon_uri,
                tooltip: cmd_name,
                unique_id: unique_id,
                type: cmd_type
              }

              @captured_command_cache[unique_id] ||= {
                command: MockInkCommand.new(
                  proc { ::InkToolbar::API.execute_command(cmd_id) },
                  cmd_name
                )
              }
            end

            label = ""
            owner_name = ""
            is_system = false

            case wf_type_sym
            when :custom_virtual
              label = "虚拟工具栏"
              owner_name = "InkToolbar 工作流"
            when :custom_real
              label = "自定义工具栏"
              owner_name = "InkToolbar 工作流"
            when :native
              label = "原生工具"
              owner_name = "SketchUp 工具"
            when :shadow
              label = "影子工具栏"
              owner_name = "InkToolbar 工作流"
            else
              label = "InkToolbar"
              owner_name = "InkToolbar 工作流"
            end

            results << {
              name: wf_name,
              icons: icons,
              ink_type_label: label,
              ink_owner_name: owner_name,
              owner_is_system: is_system,
              owner_type: wf_type_sym.to_s,
              is_active: false
            }
          end
        rescue => e
          puts "[InkStone Error] InkToolbar 数据处理错误: #{e.message}"
        end
        results
      end

      def _fetch_specific_ink_toolbars(names)
        results = []
        return results if names.empty? || !defined?(::InkToolbar::API)

        begin
          all_wfs = ::InkToolbar::API.get_all_workflows
          names.each do |target_name|
            found_wf = all_wfs.find { |w| (w[:name] || w['name']) == target_name }
            next unless found_wf

            details = ::InkToolbar::API.get_workflow_details(target_name)
            next unless details

            icons = []
            commands = details[:commands] || details['commands'] || []

            commands.each do |cmd|
              cmd_type = cmd[:type] || cmd['type']
              next if cmd_type == 'separator'

              cmd_icon_base64 = cmd[:icon_base64] || cmd['icon_base64']
              cmd_name = cmd[:name] || cmd['name']
              cmd_id = cmd[:id] || cmd['id']

              icon_uri = cmd_icon_base64
              if icon_uri && !icon_uri.start_with?('data:')
                icon_uri = "data:image/png;base64,#{icon_uri}"
              end

              unique_id = "INK_#{cmd_id}"
              icons << {
                icon_data_uri: icon_uri,
                tooltip: cmd_name,
                unique_id: unique_id,
                type: cmd_type
              }

              @captured_command_cache[unique_id] ||= {
                command: MockInkCommand.new(
                  proc { ::InkToolbar::API.execute_command(cmd_id) },
                  cmd_name
                )
              }
            end

            results << { name: target_name, icons: icons }
          end
        rescue => e
          puts "[InkStone Error] Exception in _fetch_specific_ink_toolbars: #{e.message}"
        end
        results
      end

      # --- 辅助方法：从 Base64 数据流创建临时 RBZ 文件 ---
      def _create_temp_rbz_from_base64(base64_string)
        begin
          # 去除 Base64 头部标识 (如 data:application/zip;base64,)
          base64_data = base64_string.include?(',') ? base64_string.split(',', 2).last : base64_string
          binary_data = Base64.decode64(base64_data)
          
          # 在临时目录生成文件
          temp_file_path = File.join(Dir.tmpdir, "inkstone_drop_#{Time.now.to_i}_#{rand(1000)}.rbz")
          File.binwrite(temp_file_path, binary_data)
          
          return temp_file_path
        rescue => e
          puts "青砚集: 创建临时 RBZ 文件失败: #{e.message}"
          return nil
        end
      end

      # --- 辅助方法：批量计算插件体积 (纯内存会话用) ---
      def request_plugin_sizes(targets)
        @session_plugin_sizes ||= {} # 确保内存变量已初始化
        sizes_map = {}
        
        targets.each do |t|
          script_name = t['script_name']
          assoc_folder = t['assoc_folder']
          
          # 计算体积
          size = _calculate_plugin_size_bytes(script_name, assoc_folder)
          sizes_map[script_name] = size
          
          # 把算出来的体积存入本次 SU 会话的内存中
          @session_plugin_sizes[script_name.to_sym] = size
        end
        
        if @uninstaller_dialog && @uninstaller_dialog.is_visible?
          @uninstaller_dialog.call_js('app.applyPluginSizes', sizes_map)
        end
      end

      # --- 辅助方法：计算单个插件体积 (展开详情时按需触发) ---
      def request_single_plugin_size(data)
        script_name = data['script_name']
        assoc_folder = data['assoc_folder']
        return unless script_name
        
        @session_plugin_sizes ||= {}
        
        # 1. 尝试从内存读取（如果是已检测过的，瞬间返回）
        size = @session_plugin_sizes[script_name.to_sym]
        
        # 2. 如果内存中没有，才执行物理计算并存入内存
        if size.nil?
          size = _calculate_plugin_size_bytes(script_name, assoc_folder)
          @session_plugin_sizes[script_name.to_sym] = size
        end
        
        # 3. 把单条数据送回前端
        if @uninstaller_dialog && @uninstaller_dialog.is_visible?
          @uninstaller_dialog.call_js('app.applySinglePluginSize', { 'script_name' => script_name, 'size_bytes' => size })
        end
      end

      # --- 辅助方法：安全计算文件夹体积 (递归，无视任何特殊字符) ---
      def _get_dir_size_safe(dir_path)
        size = 0
        return size unless File.directory?(dir_path)
        
        # 使用 Dir.foreach 代替 Dir.glob，彻底杜绝正则/通配符导致的路径解析崩溃
        Dir.foreach(dir_path) do |f|
          next if f == '.' || f == '..'
          path = File.join(dir_path, f)
          if File.file?(path)
            size += File.size(path)
          elsif File.directory?(path)
            size += _get_dir_size_safe(path)
          end
        end
        size
      end

      # --- 辅助方法：计算插件物理体积 (返回精确的 Bytes 字节数) ---
      def _calculate_plugin_size_bytes(script_name, associated_folder)
        plugins_root = Sketchup.find_support_file('Plugins')
        return 0 unless plugins_root
        
        total_size = 0
        
        # 1. 计算引导文件体积
        script_path = File.join(plugins_root, script_name)
        total_size += File.size(script_path) if File.exist?(script_path)
        
        # 2. 计算关联文件夹体积
        if associated_folder && !associated_folder.empty?
          folder_path = File.join(plugins_root, associated_folder)
          total_size += _get_dir_size_safe(folder_path)
        end
        
        total_size
      end

      # ============================================================================
      # 核心数据引擎：查询所有工具栏在各个标签页（Box）中的收纳情况
      # ============================================================================
      def _build_toolbar_usage_map
        usage_map = {}
        db = @config_manager.instance_variable_get(:@db)
        return usage_map unless db

        begin
          # 必须把 b.id AS box_id 加入查询
          query = <<-SQL
            SELECT b.id AS box_id, b.name AS box_name, b.custom_icon, b.toolbar_order, t.name AS tab_name, t.emoji AS tab_emoji
            FROM boxes b
            LEFT JOIN tabs t ON b.tab_id = t.id
          SQL
          
          db.execute(query).each do |row|
            box_id = row['box_id'].to_s # 提取真实 ID
            box_name = row['box_name'].to_s
            tab_name = row['tab_name'].to_s
            tab_name = "未分类" if tab_name.empty?
            tab_emoji = row['tab_emoji'] || '📁'
            box_icon = row['custom_icon']
            order_json = row['toolbar_order']
            
            next if order_json.nil? || order_json.strip.empty?
            
            begin
              tb_names = JSON.parse(order_json)
              if tb_names.is_a?(Array)
                tb_names.each do |tb_name|
                  tb_name_str = tb_name.to_s
                  usage_map[tb_name_str] ||= []
                  
                  # 防止同一工具集内的重复记录
                  unless usage_map[tb_name_str].any? { |info| info[:box_name] == box_name && info[:tab_name] == tab_name }
                    usage_map[tb_name_str] << {
                      box_id: box_id, # 封装进发往前端的数据包中
                      box_name: box_name,
                      tab_name: tab_name,
                      tab_emoji: tab_emoji,
                      box_icon: box_icon
                    }
                  end
                end
              end
            rescue JSON::ParserError
              # 忽略个别损坏的 JSON
            end
          end
        rescue => e
          puts "[青砚集] 获取工具栏收纳数据失败: #{e.message}"
        end
        
        usage_map
      end

      # ============================================================================
      # 接口 1：处理单插件懒加载收纳信息请求
      # ============================================================================
      def request_single_plugin_usage(data)
        script_name = data['script_name']
        toolbar_names = data['toolbar_names'] || []
        
        # 获取全量映射表（SQLite 在本地执行极快，几十毫秒级别）
        full_usage_map = _build_toolbar_usage_map
        
        # 针对前端传入的工具栏，提取对应的收纳信息
        result_map = {}
        toolbar_names.each do |tb_name|
          result_map[tb_name] = full_usage_map[tb_name] || []
        end
        
        payload = {
          script_name: script_name,
          usage_map: result_map
        }
        
        # 将结果打回给前端 Vue 处理
        @uninstaller_dialog.call_js('app.applySinglePluginUsage', payload)
      end

      # ============================================================================
      # 接口 2：处理全局探测收纳信息请求
      # ============================================================================
      def request_all_plugins_usage
        # 直接获取全量映射表
        full_usage_map = _build_toolbar_usage_map
        
        # 将整个图谱打回给前端 Vue
        @uninstaller_dialog.call_js('app.applyAllPluginsUsage', full_usage_map)
      end

      # --- 辅助方法：应用自定义 Tooltip 覆盖 ---
      def _apply_custom_tooltips(toolbars_data)
        # 从独立 JSON 中加载映射表
        custom_tooltips = @config_manager.load_custom_tooltips
        return toolbars_data if custom_tooltips.empty?

        toolbars_data.each do |tb|
          (tb[:icons] || []).each do |icon|
            # 兼容 Symbol 和 String 键
            uid = icon[:unique_id] || icon["unique_id"]
            
            if uid && custom_tooltips.key?(uid)
              icon[:tooltip] = custom_tooltips[uid]
              icon[:is_custom_name] = true # 新增一个标识，前端可以用来做特殊UI标记
            end
          end
        end
        
        toolbars_data
      end

      # 统一的加载执行与工具栏异步监控逻辑
      def _load_and_monitor_toolbars(target_path, loader_name)
        # 1. 记录初始快照 (记录名字列表，因为对象可能还没创建)
        initial_toolbar_names = []
        ObjectSpace.each_object(UI::Toolbar) { |t| initial_toolbar_names << t.name }
        snapshot_before = @toolbar_sandbox.capture_current_commands
      
        # 2. 执行核心加载
        success = require_with_dependency_support(target_path, loader_name)
        
        if success
          # 3. 阶段一：即刻捕获并处理 (处理那些加载完瞬间弹出的工具栏)
          new_tbs, snapshot_after = @toolbar_sandbox.capture_and_get_new_toolbars_data(snapshot_before, hide: true)
          @captured_command_cache.merge!(snapshot_after) if snapshot_after
          
          # 4. 阶段二：开启异步轮询监控 (处理延迟弹出的工具栏)
          # 策略：0.5秒一次，持续3秒(共6次)，只要抓到一个新工具栏就收工
          attempts = 0
          max_attempts = 6
          
          # 定义一个内部检查闭包，减少重复代码
          check_and_hide_new = lambda do
            current_names = []
            ObjectSpace.each_object(UI::Toolbar) { |t| current_names << t.name }
            
            # 找出名单外的新面孔
            added_names = (current_names - initial_toolbar_names).uniq
            
            if !added_names.empty?
              # 抓到了！执行隐藏
              ObjectSpace.each_object(UI::Toolbar) do |t|
                if added_names.include?(t.name) && t.visible?
                  t.hide
                end
              end
              puts "  -> [监控中] 捕获并隐藏了延迟出现的工具栏: #{added_names.join(', ')}"
              return true # 成功发现
            end
            false # 没发现
          end
      
          # 如果即刻处理没抓到，或者想双重保险，启动 Timer
          timer_id = UI.start_timer(0.5, true) do
            attempts += 1
            found = check_and_hide_new.call
            
            if found || attempts >= max_attempts
              UI.stop_timer(timer_id)
              puts "  -> [监控结束] 耗时 #{attempts * 0.5}s, #{found ? '已成功拦截' : '未发现更多工具栏'}。"
            end
          end
      
          return true
        else
          puts "  -> 加载中止或失败。"
          return false
        end
      end

      # 辅助方法：根据加载器和内存对象寻找关联文件夹
      # @param pure_name [String] 不带后缀的 rb 文件名 (如 "Fredo6_Curviloft")
      # @param plugins_root [String] Plugins 根目录
      # @param ext_obj [SketchupExtension, nil] 探测过程中新发现的内存对象
      def _find_associated_folder(pure_name, plugins_root, ext_obj = nil)
        # --- 途径 1: 内存优先 ---
        if ext_obj && ext_obj.respond_to?(:path)
          # 获取内存中注册的路径 (通常是绝对路径)
          # 提取文件名作为文件夹名猜测 (例如 C:/.../Fredo6_Curviloft.rb -> Fredo6_Curviloft)
          mem_guess = File.basename(ext_obj.path, ".*")
          target_path = File.join(plugins_root, mem_guess)
          
          return mem_guess if File.directory?(target_path)
        end
      
        # --- 途径 2: 逻辑猜测 (只有内存获取失败才执行) ---
        # 按照优先级排列猜测列表
        guesses = [
          pure_name,                       # 1. 完全一致
          pure_name.sub(/^[!_zZ\s]+/, ''), # 2. 去掉常见的排序前缀 (如 ! 或 z_)
          "!" + pure_name,                 # 3. 补全可能的 ! 前缀
          "_" + pure_name                  # 4. 补全可能的 _ 前缀
        ]
      
        guesses.uniq.each do |guess|
          next if guess.nil? || guess.empty?
          
          # 路径校验
          target_path = File.join(plugins_root, guess)
          return guess if File.directory?(target_path)
        end
      
        # --- 途径 3: 模糊匹配 (最后的尝试) ---
        all_dirs = Dir.entries(plugins_root).select do |e| 
          File.directory?(File.join(plugins_root, e)) && !['.', '..'].include?(e) 
        end
        
        match = all_dirs.find do |dir|
          d_low = dir.downcase
          clean_p = pure_name.downcase.sub(/^[!_zZ\s]+/, '')
          clean_d = d_low.sub(/^[!_zZ\s]+/, '')
          # 只要文件夹名包含清理后的文件名，或者反之
          d_low.include?(clean_p) || clean_p.include?(clean_d)
        end
      
        # 最终把关：如果模糊匹配到了，依然要确保物理存在（理论上 Dir.entries 出来的肯定存在，但这里做双保险）
        if match && File.directory?(File.join(plugins_root, match))
          return match
        end
      
        # --- 最终失败: 留空 ---
        ""
      end
      
      # --- 辅助方法：处理插件启用后的缓存清理 (数据一致性核心) ---
      def _update_cache_state_for_enabled_plugin(script_name)
        cache = @config_manager.load_cached_plugins_info
        return unless cache.key?(script_name.to_sym)
        
        cache_changed = false
        cached_data = cache[script_name.to_sym]
        
        if @config_manager.is_plugin_tracked?(script_name)
          # --- 分支 A: 已纳管插件 (Tracked) ---
          # 启用后，所有数据（含菜单）均从 SQL 读取，缓存已无意义，直接删除
          puts "青砚集: [缓存一致性] 插件 '#{script_name}' 已启用 (Tracked)，完全清理冗余快照。"
          cache.delete(script_name.to_sym)
          cache_changed = true
          
        else
          # --- 分支 B: 其他渠道插件 (Loose) ---
          # 提取现有数据进行清理合并
          saved_toolbars = cached_data[:toolbars] || cached_data[:captured_toolbars]
          saved_icon = cached_data[:icon]
          saved_previews = cached_data[:toolbar_previews]
          saved_menu_commands = cached_data[:menu_commands]
          
          # 只要有任何一项核心 UI 或功能数据，就进行保留（压缩条目）
          if (saved_toolbars && !saved_toolbars.empty?) || saved_icon || (saved_menu_commands && !saved_menu_commands.empty?)
            puts "青砚集: [缓存一致性] 插件 '#{script_name}' 已启用 (Loose)，保留关键 UI 及菜单数据。"
            
            new_entry = {}
            new_entry[:toolbars] = saved_toolbars if saved_toolbars
            new_entry[:icon] = saved_icon if saved_icon
            new_entry[:toolbar_previews] = saved_previews if saved_previews
            new_entry[:menu_commands] = saved_menu_commands if saved_menu_commands
            
            cache[script_name.to_sym] = new_entry
            cache_changed = true
          else
            # 无有效数据的废弃条目才清理
            cache.delete(script_name.to_sym)
            cache_changed = true
          end
        end
        
        @config_manager.save_cached_plugins_info(cache) if cache_changed
      end

      # 首次安装批量检测逻辑 (V2: 预检测 + 防Bug)
      def prompt_initial_bulk_detection
        plugins_root = Sketchup.find_support_file('Plugins')
        return unless plugins_root && Dir.exist?(plugins_root)
        
        # --- 步骤 1: 先静默扫描，判断是否有必要弹窗 ---
        
        # 扫描所有可能的插件文件
        all_scripts = Dir.glob(File.join(plugins_root, "*.{rb,rb!,rbs,rbs!,rbe,rbe!}"))
        
        # 过滤排除项 (只保留真正需要检测的第三方插件)
        scripts_to_schedule = all_scripts.select do |path|
          filename = File.basename(path)
          basename_no_ext = File.basename(path, ".*").chomp('!')
          
          # 排除青砚集自身
          next false if filename.include?('InkStone_Manager')
          
          # 排除受保护的系统插件 (使用现有的 PROTECTED_PLUGINS 常量)
          # 检查完整文件名 (如 su_sandbox.rb) 或 基础名 (如 su_sandbox)
          next false if PROTECTED_PLUGINS.key?(filename.chomp('!')) || PROTECTED_PLUGINS.key?(basename_no_ext + ".rb")
          
          true
        end
        
        # 核心逻辑：如果没有第三方插件，直接返回，不打扰用户 (不显示欢迎窗口)
        if scripts_to_schedule.empty?
          puts "青砚集: 首次安装检测 - 环境纯净，跳过引导。"
          return
        end
        
        # --- 步骤 2: 使用防死循环的 Timer 弹窗 ---
        
        # 必须先定义变量为 nil，以便在 block 内部捕获这个变量的引用
        timer_id = nil
        
        timer_id = UI.start_timer(1.0, false) do
          # 核心防Bug技巧
          # 在执行任何 UI 操作前，显式停止计时器。
          # 这可以防止因 messageBox 阻塞线程而导致 SketchUp 误以为计时器未完成从而重复触发。
          UI.stop_timer(timer_id) if timer_id
          # 技巧结束
          
          msg = "欢迎使用 InkStone 青砚集!\n\n" \
                "检测到您是非全新环境首次安装.\n" \
                "为了让您已有的 #{scripts_to_schedule.length} 个插件显示正确信息,需要对它们进行一次扫描.\n\n" \
                "是否立即将它们加入 [ 待检测队列 ]?\n" \
                "(这需要您在稍后重启 SketchUp)"
          
          result = UI.messagebox(msg, MB_YESNO)
          
          if result == IDYES
            # 调用现有的批量添加方法
            schedule_plugins_for_detection(scripts_to_schedule)
          end
        end
      end

      # --- NEW: 辅助方法 - 解析根目录脚本的真实路径 ---
      # 返回: [full_path, is_enabled] 或 nil
      def _resolve_root_script_path(script_name)
        return nil unless script_name
        plugins_root = Sketchup.find_support_file('Plugins')
        
        # 1. 尝试找 .rb (启用)
        enabled_path = File.join(plugins_root, script_name)
        return [enabled_path, true] if File.exist?(enabled_path)
        
        # 2. 尝试找 .rb! (禁用)
        disabled_path = "#{enabled_path}!"
        return [disabled_path, false] if File.exist?(disabled_path)
        
        return nil
      end

      # --- NEW: 核心加载器 - 带依赖支持的原子化加载 ---
      # 职责: 
      # 1. 检查并处理依赖 (重命名+加载)
      # 2. 处理目标插件 (重命名+加载)
      # 3. 自动恢复所有临时重命名的文件 (.rb -> .rb!)
      #
      # @param target_path [String] 目标插件的当前路径 (可能是 .rb 或 .rb!)
      # @param loader_script_name [String] 目标插件的文件名 (e.g. "Target.rb")
      # @return [Boolean] 是否加载成功
      # --- 修复版：核心加载器 - 带依赖支持的原子化加载 ---
      public # 允许 Dialog 回调调用
      def require_with_dependency_support(target_path, loader_script_name)
        restore_queue = []
        plugins_root = Sketchup.find_support_file('Plugins')
        
        # 关键修正：去掉可能存在的 ! 后缀，以匹配依赖映射表中的键名
        clean_loader_name = loader_script_name.chomp('!')
        
        begin
          # --- A. 依赖处理阶段 ---
          dependencies_map = @config_manager.get_custom_plugin_dependencies
          dep_script_name = dependencies_map[clean_loader_name] # 使用清洗后的名称查找
          
          if dep_script_name
            
            # 查找依赖文件（该方法内部已处理 .rb 和 .rb! 查找）
            dep_info = _resolve_root_script_path(dep_script_name)
            
            if dep_info.nil?
              puts "青砚集 Error: 缺失依赖插件 '#{dep_script_name}'，加载中止。"
              UI.messagebox("无法加载插件 '#{clean_loader_name}'。\n\n原因：缺失必要的依赖项 '#{dep_script_name}'。")
              return false
            end
            
            dep_path, dep_is_enabled = dep_info
            
            # 如果依赖项处于禁用状态，临时重命名以确保加载成功
            if !dep_is_enabled
              temp_enabled_dep_path = File.join(plugins_root, dep_script_name)
              begin
                File.rename(dep_path, temp_enabled_dep_path)
                restore_queue << { current: temp_enabled_dep_path, original: dep_path }
                puts "  -> [救援中] 已临时启用依赖项: #{dep_script_name}"
              rescue => e
                puts "  -> [错误] 无法重命名依赖插件: #{e.message}"
                return false
              end
              dep_path = temp_enabled_dep_path
            end
            
            # 物理加载依赖
            begin
              Sketchup.require(dep_path)
              puts "  -> [成功] 依赖项已加载。"
            rescue => e
              puts "  -> [错误] 依赖加载失败: #{e.message}"
              return false
            end
          else
            # 如果没进这里，说明 dependencies_map 里没有这个插件的依赖记录
          end
          
          # --- B. 目标插件处理阶段 ---
          path_to_load = target_path
          if target_path.end_with?('!')
             enabled_target_path = target_path.chomp('!')
             begin
               File.rename(target_path, enabled_target_path)
               restore_queue << { current: enabled_target_path, original: target_path }
               path_to_load = enabled_target_path
             rescue => e
               puts "  -> [错误] 目标插件重命名失败: #{e.message}"
               return false
             end
          end
          
          # 执行加载
          puts "青砚集: 正在加载主插件 '#{clean_loader_name}'..."
          Sketchup.require(path_to_load)
          return true
          
        rescue => e
          puts "青砚集: 加载过程发生严重错误: #{e.message}"
          return false
        ensure
          # --- D. 现场恢复阶段 ---
          unless restore_queue.empty?
            puts "青砚集: 正在恢复文件状态 (共 #{restore_queue.length} 个)..."
            restore_queue.each do |item|
              if File.exist?(item[:current])
                File.rename(item[:current], item[:original]) rescue nil
              end
            end
          end
        end
      end

      # --- REPLACED: _temporarily_load_root_plugin (已更新为使用新逻辑) ---
      def _temporarily_load_root_plugin(disabled_path, enabled_path, loader_script_name)
        # 1. 捕获加载前状态
        snapshot_before = @toolbar_sandbox.capture_current_commands
        
        # 2. 调用新的核心加载器 (它会处理重命名、依赖加载和恢复)
        # 注意：这里我们传入原始的 disabled_path，让核心加载器去处理重命名
        success = require_with_dependency_support(disabled_path, loader_script_name)
        
        if success
          # 3. 捕获新出现的工具栏并立即隐藏 (这是临时加载的特性)
          @toolbar_sandbox.capture_and_get_new_toolbars_data(snapshot_before, hide: true)
          puts "    -> 插件临时加载成功 (工具栏已隐藏): '#{loader_script_name}'"
          return true
        else
          return false
        end
      end

      # 辅助方法：检查沙箱内文件夹是否被其他插件（包括同一RBZ包内的其他插件）共享
      # 新增 exclude_script 参数，用于排除当前要删除的脚本自身对文件夹的引用
      def _is_folder_shared_in_sandbox(sandbox_id, current_rbz_record_id, folder_name, exclude_script: nil)
        all_plugins_in_sandbox = @config_manager.get_plugins_for_sandbox(sandbox_id)
      
        all_plugins_in_sandbox.any? do |plugin_record| # 遍历沙箱内所有 RBZ 记录
          display_info = plugin_record[:display_info] || {}
      
          # --- 检查点 A 加入排除逻辑 ---
          is_in_root_items = (display_info[:root_items] || []).include?(folder_name)
      
          # 只有当文件夹在 root_items 中，【并且】这个记录【不是】当前正在操作的 RBZ 包时，才算共享
          next true if is_in_root_items && plugin_record[:id] != current_rbz_record_id
      
          # 检查点 B: 文件夹名是否是【任何一个 RBZ 记录】内【任何一个插件】的 associated_folder？
          (display_info[:contained_plugins] || []).any? do |contained_plugin|
            # 【排除逻辑】: 只有当 RBZ ID 和脚本名都匹配时才排除
            next false if plugin_record[:id] == current_rbz_record_id && contained_plugin[:loader_script_name] == exclude_script
            # 否则检查 associated_folder
            contained_plugin[:associated_folder] == folder_name
          end
        end
      end

      # 辅助方法：根据剩余的 contained_plugins 推导出新的 root_items 列表
      def _derive_root_items_from_contained(box_path, contained_plugins)
        derived_root_items = Set.new
        contained_plugins.each do |plugin|
          # 添加脚本文件本身
          derived_root_items.add(plugin[:loader_script_name]) if plugin[:loader_script_name]
          # 添加真实存在的关联文件夹
          if plugin[:associated_folder] && Dir.exist?(File.join(box_path, plugin[:associated_folder]))
             derived_root_items.add(plugin[:associated_folder])
          end
        end
        # 还要加上可能存在的、不直接关联任何剩余插件但仍需保留的其他根文件/文件夹
        # （这部分比较复杂，简单起见，暂时只基于 contained_plugins 推导）
        # 如果需要更精确，需要扫描 box_path 下的所有根条目，然后减去已确定要删除的。
        # 为了简单起见，我们先用推导的列表：
        return derived_root_items.to_a.sort
      end

      # 职责: 智能地向工具集添加或更新一个快捷方式引用，确保唯一性。
      #
      def _add_or_update_shortcut_in_collection(collection_id, loader_info, install_id)
        # 1. 加载最新的工具集清单以进行准确检查
        collection_manifest = @config_manager.load_box_manifest(collection_id)
        return unless collection_manifest
        
        loader_script_name = loader_info[:loader_script_name]
        return unless loader_script_name

        # 2. 通过 loader_script_name (最可靠的唯一标识) 查找是否已存在引用
        existing_shortcut = (collection_manifest[:plugins] || []).find do |p|
          p.dig(:display_info, :loader_script_name) == loader_script_name
        end

        # 3. 如果已存在，则静默地移除旧的引用及其关联的工具栏
        if existing_shortcut
          puts "青砚集: 在 '#{collection_manifest[:box_name]}' 中发现对 '#{loader_script_name}' 的旧引用，正在静默更新..."
          old_toolbars = existing_shortcut.dig(:display_info, :toolbars) || []
          @config_manager.remove_shortcut(existing_shortcut[:id])
          @config_manager.remove_toolbars_from_box_order(collection_id, old_toolbars) unless old_toolbars.empty?
        end

        # 4. (统一操作) 无论之前是否存在，都添加指向最新版本的引用
        plugins_root = Sketchup.find_support_file('Plugins')
        disabled_path = File.join(plugins_root, "#{loader_script_name}!")
        
        shortcut_data = {
          type: :root_shortcut,
          target_path: disabled_path,
          display_info: { 
            loader_script_name: loader_script_name,
            toolbars: loader_info[:captured_toolbars] || []
          },
          install_id: install_id
        }
        
        @config_manager.add_shortcut_to_collection(collection_id, shortcut_data)
        @config_manager.add_toolbars_to_box_order(collection_id, loader_info[:captured_toolbars] || [])
      end
      
      def _is_plugin_enabled?(loader_script_name)
        plugins_root = Sketchup.find_support_file('Plugins')
        return false unless plugins_root && loader_script_name
        # 如果 Plugins 目录下存在不带 "!" 的同名文件，则视为已启用
        File.exist?(File.join(plugins_root, loader_script_name))
      end
            
      # 新增：一个更直接的、用于根据 Base64 设置图标的私有方法
      def _set_box_icon_from_base64(box_id, base64_uri)
        return if base64_uri.nil? || base64_uri.empty?
        @config_manager.set_box_icon(box_id, base64_uri)
      end

      def update_user_path_config(new_path)
        plugin_root_dir = __dir__
        user_path_config_file = File.join(plugin_root_dir, 'user_path.json')
        default_root_path = File.join(plugin_root_dir, 'data')

        if new_path == default_root_path
          FileUtils.rm_f(user_path_config_file) if File.exist?(user_path_config_file)
        else
          File.write(user_path_config_file, JSON.pretty_generate({ custom_root_path: new_path }))
        end
      end

      def _execute_data_migration(new_root_path)
        @config_manager = ConfigManager.new # 释放文件句柄
        current_root_path = @config_manager.root_path
        
        if new_root_path.start_with?(current_root_path)
          UI.messagebox("错误：不能将数据目录移动到它自己的子目录中。")
          return
        end

        old_config_path = @config_manager.config_path
        old_plugins_path = @config_manager.plugins_path
        
        if Dir.empty?(new_root_path)
          # --- 场景A: 迁移到空目录 ---
          begin
            # 步骤1: 移动 config 目录
            FileUtils.mv(old_config_path, new_root_path) if Dir.exist?(old_config_path)
            # 步骤2: 移动 managed_plugins 目录
            FileUtils.mv(old_plugins_path, new_root_path) if Dir.exist?(old_plugins_path)

            # 步骤3: 所有文件操作成功后，才更新路径指针
            update_user_path_config(new_root_path)
            UI.messagebox("数据已成功迁移！\n\n为了确保所有更改生效，建议您重启SketchUp。")

          rescue => e
            UI.messagebox("迁移数据时发生严重错误: #{e.message}\n\n正在尝试恢复原始数据...")
            # 更安全的回滚逻辑
            # 将可能已移动到新位置的文件夹移回原处
            moved_config_path = File.join(new_root_path, 'config')
            moved_plugins_path = File.join(new_root_path, 'managed_plugins')
            FileUtils.mv(moved_config_path, old_config_path) if Dir.exist?(moved_config_path)
            FileUtils.mv(moved_plugins_path, old_plugins_path) if Dir.exist?(moved_plugins_path)
            UI.messagebox("数据恢复完成。")
            return # 迁移失败，中止
          end
        else
          # --- 场景B: 指定一个已有的非空目录 ---
          is_valid_structure = Dir.exist?(File.join(new_root_path, 'config')) && Dir.exist?(File.join(new_root_path, 'managed_plugins'))
          unless is_valid_structure
            UI.messagebox("操作失败：目标文件夹不为空，且目录结构不符合要求。")
            return
          end
          
          # 直接请求前端显示确认对话框
          @settings_dialog.call_js('app.showMigrationConfirm', new_root_path)
          return # 等待前端回调，不立即执行任何操作
        end

        # --- 统一的收尾工作 ---
        @config_manager = ConfigManager.new
        refresh_all_dialogs
      end

      # ============================================================================
      # 终极原生安装漏斗 (Unified Native Install Pipeline)
      # ============================================================================
      def _unified_rbz_install_to_root(rbz_path, options = {}, &on_complete)
        plugins_root = Sketchup.find_support_file('Plugins')
        
        original_filename = options[:original_filename] || File.basename(rbz_path)
        name = options[:name] 
        desc = options[:description_short] 
        source = 'local'
        icon_base64 = nil

        begin
          # --- 阶段一：无损解剖 ---
          root_items = []
          root_loader_scripts = []
          
          InkZip::File.open(rbz_path) do |zip_file|
            zip_file.each do |entry|
              top_level = entry.name.split('/').first
              root_items << top_level if top_level
              
              if !entry.name.include?('/') && entry.name.match?(/\.(rb|rbs|rbe)$/i)
                root_loader_scripts << entry.name
              end
            end
          end
          root_items.uniq!
          
          if root_loader_scripts.empty?
            UI.messagebox("安装失败：该 RBZ 包内未找到任何根目录引导脚本 (.rb, .rbs, .rbe)。")
            on_complete.call(nil) if on_complete
            return
          end

          # 如果传入了明确的依赖插件，在此刻(解压前)提前落库锁定羁绊
          if options[:known_dependency_script]
            root_loader_scripts.each do |script_name|
              @config_manager.set_plugin_dependency(script_name, options[:known_dependency_script])
            end
          end

          # --- 阶段二：幽灵清理与状态嗅探 (核心防重区) ---
          _reconcile_duplicate_disabled_loaders(plugins_root)
          script_states = {} 
          
          root_loader_scripts.each do |script_name|
            base_name = File.basename(script_name, '.*')
            is_physically_enabled = false
            is_physically_disabled = false
            
            # 搜索当前 Plugins 目录下的所有变体（无视后缀与大小写）
            existing_files = Dir.glob(File.join(plugins_root, "#{base_name}.{rb,rbs,rbe,rb!,rbs!,rbe!}"), File::FNM_CASEFOLD)
            
            existing_files.each do |file_path|
              if file_path.end_with?('!')
                is_physically_disabled = true
              else
                is_physically_enabled = true
              end
              # 【前置清场】：直接删除所有旧的引导文件，保证后续安装的绝对纯净！
              FileUtils.rm_f(file_path) rescue nil
            end
            
            # 判断最终的目标状态：只要检测到原插件处于禁用态 (.rb!)，即维持禁用态
            target_state = is_physically_disabled ? 'disabled' : 'enabled'
            
            in_memory = _is_plugin_loaded_in_memory?(script_name)
            script_states[script_name] = { target_state: target_state, in_memory: in_memory }
          end

          # --- 阶段三：建立 RBZ 档案 ---
          install_id = SecureRandom.uuid
          tracked_loaders = []

          # 提前将引导脚本作为占位符登记，防止被 GC 误杀
          root_loader_scripts.each do |script_name|
            tracked_loaders << {
              loader_script_name: script_name,
              captured_toolbars: [],
              menu_commands: [],
              icon: nil
            }
          end

          registry_entry = {
            id: install_id,
            rbz_name: original_filename,
            name: name,
            description_short: desc,
            icon_base64: icon_base64,
            installed_marketplace_version: nil,
            installed_at: Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ"),
            root_items: root_items,
            tracked_loaders: tracked_loaders,
            source: source,
            marketplace_plugin_id: nil
          }
          
          # 自己落库
          registry = @config_manager.load_install_registry
          registry[install_id.to_sym] = registry_entry
          @config_manager.save_install_registry(registry)

          # --- 阶段四：智能分流 (支线判断) ---
          any_in_memory = script_states.values.any? { |s| s[:in_memory] }

          if root_loader_scripts.size > 1 || any_in_memory
            # 【支线 B & C】：覆盖已在运行的插件 或 包含全家桶
            # 原生安装前，临时启用依赖，防止多文件插件内部 require 崩溃
            dep_restore_info = nil
            if options[:known_dependency_script]
              dep_info = _resolve_root_script_path(options[:known_dependency_script])
              if dep_info && !dep_info[1] # 若处于禁用状态
                temp_path = dep_info[0].chomp('!')
                File.rename(dep_info[0], temp_path) rescue nil
                dep_restore_info = { current: temp_path, original: dep_info[0] }
              end
            end
            Sketchup.install_from_archive(rbz_path, false)

            # 恢复依赖状态
            File.rename(dep_restore_info[:current], dep_restore_info[:original]) rescue nil if dep_restore_info
            
            pending_list = @config_manager.get_pending_detection_list || []
            existing_names = pending_list.map { |i| i.is_a?(Hash) ? i['name'] : i }
            
            root_loader_scripts.each do |script_name|
              state_info = script_states[script_name]
              
              # 直接使用 RBZ 中解析出的真实文件名，拒绝模糊匹配
              actual_extracted_file = File.join(plugins_root, script_name)
              
              if File.exist?(actual_extracted_file)
                # 【关键动作】：将其加入待检列表前，物理文件必须加 '!' 禁用（若已有旧 .rb! 则先删除）
                disabled_path = "#{actual_extracted_file}!"
                FileUtils.rm_f(disabled_path) if File.exist?(disabled_path)
                File.rename(actual_extracted_file, disabled_path) rescue nil
                
                disabled_script_name = File.basename(disabled_path)
                
                unless existing_names.include?(disabled_script_name)
                  pending_list << { 'name' => disabled_script_name, 'state' => state_info[:target_state] }
                end
              end
            end
            
            @config_manager.save_pending_detection_list(pending_list)
            @config_manager.reset_accumulated_success_count
            
            msg = "插件已成功覆盖/安装！\n\n由于检测到覆盖更新或该包包含多个组件，系统已将其加入[待检测队列]。\n请重新启动 SketchUp 以自动探测并恢复您之前的设置状态。"
            UI.messagebox(msg)
            on_complete.call(install_id) if on_complete

          else
            # 【支线 A】：全新单体插件 或 覆盖处于禁用状态的插件
            # 不提前原生安装，直接把 RBZ 发给加工厂
            script_name = root_loader_scripts.first
            state_info = script_states[script_name]
            
            payload = {
              'rbz_path' => rbz_path, 
              'loader_script_name' => script_name,
              'target_state' => state_info[:target_state]
            }
            
            trigger_immediate_detection(payload) do |success, entity_data|
              UI.messagebox("插件安装成功！") if success
              on_complete.call(success ? install_id : nil) if on_complete
            end
          end

        rescue => e
          UI.messagebox("安装过程发生致命错误: #{e.message}\n#{e.backtrace.first(3).join("\n")}")
          on_complete.call(nil) if on_complete
        end
      end

      # 这是最关键的修复：让通用的刷新方法总是发送完整的状态数据。
      def refresh_all_dialogs
        latest_data = @config_manager.get_display_data

        platform_info = {
          platform: RUBY_PLATFORM =~ /mingw|mswin/ ? 'windows' : 'macos'
        }
        latest_data.merge!(platform_info)
        
        if @dialog_manager&.is_visible?
          @dialog_manager.call_js('app.loadInitialData', latest_data)
        end

        if @uninstaller_dialog&.is_visible?
          @uninstaller_dialog.call_js('app.loadInitialData', latest_data)
        end
        
        if @settings_dialog&.is_visible?
          settings_data = latest_data[:settings]
          settings_data[:plugins_path] = Sketchup.find_support_file('Plugins')
          @settings_dialog.call_js('app.loadInitialData', { settings: settings_data })
        end
        if @add_system_toolbar_dialog&.is_visible?
          @add_system_toolbar_dialog.update_settings(latest_data[:settings])
        end
      end

      def _determine_final_box_name(install_result:, rbz_filename:)
        final_name = nil

        all_plugins = []
        all_toolbars = []
        if install_result.is_a?(Hash)
          plugins_list = install_result[:tracked_loaders] || install_result[:contained_plugins] || []
          all_plugins = plugins_list
          all_toolbars = all_plugins.flat_map { |p| p[:captured_toolbars] || [] }.uniq
        end

        # 优先级 1: 唯一工具栏名
        if all_toolbars.length == 1
          final_name = all_toolbars.first
        # 优先级 2: 单插件注册名
        elsif all_plugins.length == 1
          plugin = all_plugins.first
          if plugin[:name] && plugin[:name_is_registered]
            final_name = plugin[:name]
          end
        end

        # 优先级 3: RBZ 文件名 (最终备用)
        final_name ||= File.basename(rbz_filename, '.rbz').gsub(/[_ ]/, ' ').strip

        { name: final_name }
      end
      
      # 最终、完美的“无感”图标扫描逻辑 (V4)
      def _get_toolbars_for_box(box_id)
        box_manifest = @config_manager.load_box_manifest(box_id)
        box_type = box_manifest[:type] || 'sandbox'

        # 步骤1: 从 manifest 获取需要查找的工具栏全名列表
        all_toolbar_names_for_box = box_manifest[:toolbar_order] || []
        return [] if all_toolbar_names_for_box.empty?

        newly_created_toolbars = [] # 用于在 ensure 块中恢复可见性

        begin
          # 步骤2: 准备环境，临时加载插件
          snapshot_before = @toolbar_sandbox.capture_current_commands
          
          if box_type == 'collection'
            plugins_root = Sketchup.find_support_file('Plugins')
            temp_enabled_paths = []
            (box_manifest[:plugins] || []).each do |shortcut|
              target_path = shortcut[:target_path]
              next unless target_path && File.exist?(target_path)
              enabled_path = target_path.chomp('!')
              File.rename(target_path, enabled_path)
              temp_enabled_paths << enabled_path
            end
            
            $LOAD_PATH.unshift(plugins_root) unless $LOAD_PATH.include?(plugins_root)
            temp_enabled_paths.each { |p| Sketchup.require(p) rescue nil }

          else # Sandbox
            box_path = @config_manager.get_box_path(box_id)
            load_plugins_for_box(box_path, box_manifest)
          end

          # 步骤3: 捕获并“隐藏”刚刚因加载而创建的工具栏，实现“无感”
          newly_created_toolbars, snapshot_after = @toolbar_sandbox.capture_and_get_new_toolbars_data(snapshot_before)
          
          # 步骤4: 根据 manifest 中的完整列表，捕获所有需要的工具栏（系统+新增）
          all_target_toolbars, final_snapshot = @toolbar_sandbox.capture_existing_toolbars_by_name(all_toolbar_names_for_box, snapshot_after)
          
          @captured_command_cache.merge!(final_snapshot)
          
          return all_target_toolbars

        rescue => e
          puts "Error during icon analysis for box #{box_id}: #{e.message}\n#{e.backtrace.join("\n")}"
          return []
        ensure
          # 步骤5: 清理环境，无论成功与否都执行
          # 5.1 (已删除) 不再需要恢复工具栏的显示状态。
          # 5.2 将临时启用的插件恢复为禁用状态
          if box_type == 'collection' && defined?(temp_enabled_paths)
            temp_enabled_paths.each do |enabled_path|
              disabled_path = "#{enabled_path}!"
              File.rename(enabled_path, disabled_path) if File.exist?(enabled_path)
            end
          end
        end
      end
            
      # 新增一个私有辅助方法，用于在安装后自动设置图标
      def _auto_set_icon_after_install(box_id, install_info)
        return unless install_info

        if install_info[:icon_base64]
          _set_box_icon_from_base64(box_id, install_info[:icon_base64])
          return # 成功设置，结束
        end

        # --- 优先级 2: (修改) 查找第一个带工具栏的插件 ---
        all_plugins = install_info[:tracked_loaders] || install_info[:contained_plugins] || []
        
        # 遍历所有安装的插件/加载器
        all_plugins.each do |loader_info|
          # 检查当前 loader 是否有捕获到的工具栏
          captured_toolbars = loader_info[:captured_toolbars] || []
          
          # 如果找到了带有工具栏的 loader
          unless captured_toolbars.empty?
            # 获取这个 loader 的第一个工具栏名称
            first_toolbar_name = captured_toolbars.first
            
            # 使用这个名称去内存中精确查找工具栏数据
            if first_toolbar_name
              toolbars_data, _ = @toolbar_sandbox.capture_existing_toolbars_by_name([first_toolbar_name], @captured_command_cache)
              first_toolbar_data = toolbars_data.first
              
              # 如果成功获取到工具栏数据
              if first_toolbar_data
                # 获取第一个图标
                first_icon = (first_toolbar_data[:icons] || []).first
                
                # 如果图标存在且有效
                if first_icon && first_icon[:icon_data_uri]
                  # 设置图标
                  _set_box_icon_from_base64(box_id, first_icon[:icon_data_uri])
                  
                  # 成功设置后，立即跳出循环，不再查找后续插件
                  return # <--- 关键：找到第一个就结束
                end
              end
            end
          end # end unless captured_toolbars.empty?
        end # end all_plugins.each

        # 如果遍历完所有插件都找不到带图标的工具栏，则不做任何操作
        puts "青砚集: 未能在安装的插件中找到可用的图标来自动设置工具集/插件包图标。"

      end

      def _cleanup_plugin_references_and_records(old_script_paths:, registry_only: false, old_install_ids: [], new_install_id: nil)
        return if old_script_paths.empty?
        
        old_loader_names = old_script_paths.map { |p| File.basename(p).chomp('!') }

        unless registry_only
          @config_manager.remove_shortcuts_by_target_paths(old_script_paths)
        end

        registry = @config_manager.load_install_registry
        
        registry.keys.each do |install_id_sym|
          next if new_install_id && install_id_sym == new_install_id.to_sym
          entry = registry[install_id_sym]
          next unless entry
          (entry[:tracked_loaders] || []).reject! { |l| old_loader_names.include?(l[:loader_script_name]) }
        end
        
        registry.reject! { |id, entry| (entry[:tracked_loaders] || []).empty? }
        @config_manager.save_install_registry(registry)

        cache = @config_manager.load_cached_plugins_info
        old_loader_names.each { |name| cache.delete(name.to_sym) }
        @config_manager.save_cached_plugins_info(cache)
      end

      # 恢复沙箱安装核心方法（供沙箱右键安装、拖拽安装及新建沙箱安装复用）
      def _execute_install_to_sandbox(box_id, rbz_path, original_filename = nil, options = {})
        refresh = options.fetch(:refresh, true)
        box_path = @config_manager.get_box_path(box_id)
        return nil unless box_path && Dir.exist?(box_path)

        begin
          # 1. 冲突检测
          conflicts = @packer.check_for_conflicts(rbz_path, box_path, @config_manager)
          migrated_metadata = {}
          existing_plugin_id_to_potentially_remove_later = nil

          # 2. 处理冲突
          unless conflicts.empty?
            conflict_names = conflicts.map { |c| "'#{c[:plugin_name]}'" }.uniq.join(", ")
            message = "插件包中已存在冲突文件/插件: #{conflict_names}。\n\n是否要覆盖这些冲突项并安装新插件？"
            return nil if UI.messagebox(message, MB_YESNO) == IDNO

            all_sandbox_plugins = @config_manager.get_plugins_for_sandbox(box_id)
            conflicts.each do |conflict|
              old_path = conflict[:existing_path]
              incoming_script_name = conflict[:incoming_script]
              safely_delete_plugin_items([old_path])

              all_sandbox_plugins.each do |existing_plugin|
                old_loader_info = (existing_plugin.dig(:display_info, :contained_plugins) || []).find do |cp|
                  cp[:loader_script_name] == File.basename(old_path).chomp('!')
                end
                if old_loader_info
                  migrated_metadata[incoming_script_name] = old_loader_info
                  if (existing_plugin.dig(:display_info, :contained_plugins) || []).length == 1
                    existing_plugin_id_to_potentially_remove_later = existing_plugin[:id]
                  end
                  break
                end
              end
            end
          end

          # 3. 调用 Packer 解压并记录到沙箱数据库
          success, message, new_plugin_data_display_info = @packer.install_rbz_into_sandbox(
            rbz_path,
            box_id,
            original_filename,
            options,
            migrated_metadata: migrated_metadata
          )

          unless success
            UI.messagebox("插件安装失败：#{message}")
            return nil
          end

          # 4. 清理可能变为空的旧记录
          if existing_plugin_id_to_potentially_remove_later
            old_plugin_record = @config_manager.get_sandbox_plugin_record(existing_plugin_id_to_potentially_remove_later)
            if old_plugin_record && (old_plugin_record.dig(:display_info, :contained_plugins) || []).empty?
              @config_manager.remove_sandbox_plugin_record(existing_plugin_id_to_potentially_remove_later)
            end
          end

          # 5. 将新捕获的工具栏加入沙箱工具栏排序
          newly_captured_toolbars = (new_plugin_data_display_info[:contained_plugins] || []).flat_map do |plugin|
            plugin[:captured_toolbars] || []
          end.uniq

          unless newly_captured_toolbars.empty?
            @config_manager.add_toolbars_to_box_order(box_id, newly_captured_toolbars)
          end

          # 6. 刷新主界面与管理面板
          if refresh
            request_box_content(box_id, true, true)
            refresh_all_dialogs
            request_uninstallable_items(box_id) if @uninstaller_dialog&.is_visible?
          end

          return new_plugin_data_display_info
        rescue => e
          UI.messagebox("沙箱安装过程中发生意外错误: #{e.message}\n请查看 Ruby 控制台了解详情。")
          puts "沙箱安装意外错误: #{e.message}\n#{e.backtrace.join("\n")}"
          return nil
        end
      end

      # 统一去重：当处于禁用态的插件同时存在 .rb 与 .rb!（含 .rbs/.rbe）时，
      # 删除原本的旧 .rb!，并将新 .rb 重命名为 .rb!，保证磁盘上仅保留唯一引导文件且维持禁用态。
      def _reconcile_duplicate_disabled_loaders(plugins_root = nil)
        plugins_root ||= Sketchup.find_support_file('Plugins')
        return unless plugins_root && Dir.exist?(plugins_root)

        disabled_files = Dir.glob(File.join(plugins_root, "*.{rb!,rbs!,rbe!}"), File::FNM_CASEFOLD)
        disabled_files.each do |disabled_path|
          clean_name = File.basename(disabled_path).chomp('!')
          base_no_ext = File.basename(clean_name, '.*')
          next if clean_name == 'InkStone_Manager.rb' || clean_name == '!_ink_start_helper.rb'
          next if PROTECTED_PLUGINS.key?(clean_name) || PROTECTED_PLUGINS.key?("#{base_no_ext}.rb")

          matching_enabled = Dir.glob(File.join(plugins_root, "#{base_no_ext}.{rb,rbs,rbe}"), File::FNM_CASEFOLD).first
          if matching_enabled && File.exist?(matching_enabled)
            begin
              FileUtils.rm_f(disabled_path)
              new_disabled_path = "#{matching_enabled}!"
              FileUtils.rm_f(new_disabled_path) if File.exist?(new_disabled_path)
              File.rename(matching_enabled, new_disabled_path)
              puts "青砚集: 检测到禁用插件重复引导文件，已用新文件覆盖并保持禁用 -> #{File.basename(new_disabled_path)}"
            rescue => e
              puts "青砚集: 处理重复引导文件失败 (#{clean_name}): #{e.message}"
            end
          end
        end
      end

      # 新增：用于模糊匹配的名称净化工具
      def _sanitize_for_matching(name)
        return "" if name.nil?
        name.to_s.gsub(/[^a-zA-Z0-9]/, '').downcase
      end

      def safely_delete_plugin_items(items_to_delete)
        trash_path = File.join(@config_manager.plugins_path, ".trash")
        FileUtils.mkdir_p(trash_path) unless Dir.exist?(trash_path)
        failed_items = []
      
        # 添加日志
        puts "  -> safely_delete_plugin_items: Received items: #{items_to_delete.inspect}"
      
        items_to_delete.compact.each do |path|
          # 添加日志
          puts "    -> Processing path: #{path}"
          next unless File.exist?(path) || Dir.exist?(path) # Skip if already gone
      
          begin
            # 添加日志
            puts "      -> Attempting FileUtils.rm_rf..."
            FileUtils.rm_rf(path) # <--- This handles both files and folders recursively
      
            # 添加日志
            # 检查是否真的删除了
            still_exists = File.exist?(path) || Dir.exist?(path)
            puts "      -> rm_rf finished. Still exists? #{still_exists}"
      
            # Check if deletion actually worked
            raise "Deletion failed silently" if still_exists # 使用检查结果
      
          rescue => e # Catch Exception or specific FileUtils errors
            # 添加日志
            puts "      -> ERROR during rm_rf: #{e.message}. Attempting to move to trash..."
            # Deletion failed, try moving to trash
            begin
              destination = File.join(trash_path, "#{File.basename(path)}_#{Time.now.to_i}")
              FileUtils.mv(path, destination)
              # 添加日志
              puts "        -> Moved to trash successfully."
            rescue => mv_e # Catch move errors
              # 添加日志
              puts "        -> ERROR: Failed to move to trash: #{mv_e.message}"
              # Move also failed
              failed_items << path
              puts "ERROR: Failed to delete or move '#{path}': #{e.message} / #{mv_e.message}" # Log more details
            end
          end
        end
        # 添加日志
        puts "  -> safely_delete_plugin_items: Returning failed items: #{failed_items.inspect}"
        return failed_items
      end

      def perform_background_data_sync
        # 使用计时器，确保这个任务在后台运行，不阻塞UI
        UI.start_timer(0.2, false) do
          begin
            all_live_plugins = identify_root_plugins # 获取所有插件的最新状态
            registry = @config_manager.load_install_registry
            
            # 创建一个快速查找表，用于通过脚本名找到其所属的安装包ID
            script_to_install_map = {}
            registry.each do |install_id, entry|
              (entry[:tracked_loaders] || []).each do |loader|
                script_to_install_map[loader[:loader_script]] = install_id
              end
            end

            # 遍历所有实时扫描到的插件
            all_live_plugins.each do |live_plugin|
              # 我们只关心已启用的插件，因为只有它们才有最准确的实时信息
              next unless live_plugin[:is_enabled]
              
              loader_name = live_plugin[:loader_script_name]
              install_id = script_to_install_map[loader_name]

              # 如果是已追踪的插件
              if install_id
                # 准备要更新的信息
                new_info = {
                  name: live_plugin[:name],
                  creator: live_plugin[:author],
                  version: live_plugin[:version]
                }
                # 调用ConfigManager去更新注册表（我们需要新增这个方法）
                @config_manager.update_plugin_details_in_registry(install_id, loader_name, new_info)
              end
              
              # 对于孤立插件，其信息在 identify_root_plugins 时可能已更新，
              # 但我们也可以在这里添加更新 cached_plugin_info.json 的逻辑（如果需要）
            end
          rescue => e
            puts "青砚集: 后台数据同步失败: #{e.message}"
          end
        end
      end

      # 辅助方法 1: 查找某个插件被哪些“插件集”引用了 (V3 - 最终修复版)
      def find_plugin_references(loader_script_name)
        references = []
        # 直接访问 ConfigManager 实例以获取数据库连接
        db = @config_manager.instance_variable_get(:@db)
        return references unless db

        begin
          # 使用 SQL 查询直接查找所有引用了该插件的快捷方式
          # 我们联结了 boxes 和 tabs 表，以便一次性获取所有需要的信息
          query = <<-SQL
            SELECT
              b.id,
              b.name,
              b.custom_icon AS icon,
              t.name AS tab_name,
              t.emoji AS tab_emoji
            FROM shortcuts s
            JOIN boxes b ON s.box_id = b.id
            JOIN tabs t ON b.tab_id = t.id
            WHERE s.display_info LIKE ?
          SQL
          
          # --- 核心修正 ---
          # 新的搜索模式，在 display_info 的 JSON 字符串中精确查找 loader_script_name
          search_pattern = "%\"loader_script_name\":\"#{loader_script_name}\"%"
          
          rows = db.execute(query, search_pattern)
          
          rows.each do |row|
            references << {
              id: row['id'],
              name: row['name'],
              icon: row['icon'],
              tab_name: row['tab_name'],
              tab_emoji: row['tab_emoji']
            }
          end
        rescue => e
          puts "青砚集: 查找插件引用时发生数据库错误: #{e.message}"
        end
        
        return references
      end

      # 辅助方法 2: 从所有“插件集”中，移除对某个插件的引用 (V2 - 最终修复版)
      def remove_plugin_references_from_all_collections(loader_script_name)
        db = @config_manager.instance_variable_get(:@db)
        return unless db

        begin
          # --- 核心修正 ---
          # 使用与 find_plugin_references 相同的搜索模式
          search_pattern = "%\"loader_script_name\":\"#{loader_script_name}\"%"
          
          # 1. 找出所有相关的快捷方式及其所属的工具集
          # 注意：这里我们不再需要 display_info 的内容，因为工具栏引用是在别处处理的
          shortcuts_to_remove = db.execute("SELECT id, box_id FROM shortcuts WHERE display_info LIKE ?", search_pattern)
          return if shortcuts_to_remove.empty?

          box_ids_to_update = shortcuts_to_remove.map { |s| s['box_id'] }.uniq
          
          # (可选但推荐) 查找需要清理的工具栏。
          # 我们需要从 install_registry 或 cache 中获取工具栏信息
          toolbars_to_remove = []
          registry = @config_manager.load_install_registry
          registry.each_value do |entry|
            loader = (entry[:tracked_loaders] || []).find { |l| l[:loader_script_name] == loader_script_name }
            if loader && loader[:captured_toolbars]
              toolbars_to_remove = loader[:captured_toolbars]
              break
            end
          end
          
          # 2. 从数据库中删除这些快捷方式
          db.execute("DELETE FROM shortcuts WHERE display_info LIKE ?", search_pattern)
          
          # 3. 更新受影响的工具集，从中移除相关的工具栏引用
          box_ids_to_update.each do |box_id|
            @config_manager.remove_toolbars_from_box_order(box_id, toolbars_to_remove) unless toolbars_to_remove.empty?
          end
        rescue => e
          puts "青砚集: 从所有集合中移除引用时发生数据库错误: #{e.message}"
        end
      end

      def open_folder_in_explorer(path)
        return unless path && Dir.exist?(path)
        begin
          # 优先判断是否为 macOS
          if RUBY_PLATFORM.include?('darwin')
            UI.openURL("file:///#{path}")
          else # Windows
            windows_path = path.gsub('/', '\\')
            system("explorer \"#{windows_path}\"")
          end
        rescue => e
          UI.messagebox("打开文件夹时发生未知错误: #{e.message}")
        end
      end

      # V3.4: Smarter handling of absolute Extension.@path within current scope
      def build_plugin_entity(script_path, all_folders_in_scope, all_registered_extensions, claimed_folders = Set.new)
        current_dir = File.dirname(script_path)
        script_name = File.basename(script_path)
        basename_no_ext = File.basename(script_path, '.*').chomp('!')
      
        entity = {
          name: basename_no_ext,
          loader_script_name: basename_no_ext + File.extname(script_path).gsub('!', ''),
          author: nil,
          version: nil,
          is_enabled: !script_path.end_with?('!'),
          script_path: script_path,
          description: nil,
          associated_folder: nil,
          associated_folder_path: nil,
          file_mtime: File.exist?(script_path) ? File.mtime(script_path).utc.iso8601 : nil,
          toolbar_previews: {},
          icon: nil # 最终主图标
        }
      
        # 基础尝试：从现有扩展中找（虽然探测时会有更强力的“抢夺”逻辑，这里仍保留基础匹配）
        ext = all_registered_extensions.find { |e| 
          e.instance_variable_get(:@extension_path) == script_path 
        }
      
        if ext
          entity[:name] = ext.name
          entity[:author] = ext.creator
          entity[:version] = ext.version
          entity[:description] = ext.description
        end
      
        # 简单的文件夹关联尝试
        available_folders = all_folders_in_scope.reject { |f| claimed_folders.include?(f) }
        match = available_folders.find { |f| f.casecmp(basename_no_ext) == 0 }
        if match
          entity[:associated_folder] = match
          entity[:associated_folder_path] = File.join(current_dir, match)
        end
      
        return [entity, !ext.nil?]
      end

      # ============================================================================
      # 纯静态全盘扫描引擎 (绝对禁止 require)
      # ============================================================================
      def identify_root_plugins
        plugins_root = Sketchup.find_support_file('Plugins')
        return [] unless plugins_root && Dir.exist?(plugins_root)

        # 扫描前先清理同时存在 .rb 与 .rb! 的禁用态重复引导文件
        _reconcile_duplicate_disabled_loaders(plugins_root)

        all_folders = Dir.entries(plugins_root).select { |entry| File.directory?(File.join(plugins_root, entry)) && !['.', '..'].include?(entry) }
        all_registered_extensions = Sketchup.extensions.to_a
        claimed_folders = Set.new
        entities = []

        all_scripts = Dir.glob(File.join(plugins_root, "*.{rb,rbs,rbe,rb!,rbs!,rbe!}"))

        all_scripts.each do |script_path|
          # 砍掉旧版的幽灵加载，直接将文件推入实体构建器
          entity, _ = build_plugin_entity(script_path, all_folders, all_registered_extensions, claimed_folders)
          claimed_folders.add(entity[:associated_folder]) if entity[:associated_folder]
          entities << entity
        end

        entities
      end

      # V2: 新增一个独立的、用于捕获单个插件信息的方法 (可传入安全检查列表)
      def identify_single_root_plugin(script_path, claimed_folders = Set.new)
         return {} unless script_path && !script_path.empty?
         plugins_root = File.dirname(script_path)
         all_folders = Dir.entries(plugins_root).select { |e| File.directory?(File.join(plugins_root, e)) && !['.', '..'].include?(e) }
         all_extensions = Sketchup.extensions.to_a
         entity, _ = build_plugin_entity(script_path, all_folders, all_extensions, claimed_folders)
         return entity
      end

      def sanitize_for_pinyin(text)
        # 只保留中文字符、字母、数字和空格，移除所有其他特殊符号
        text.to_s.gsub(/[^\u4e00-\u9fa5a-zA-Z0-9\s]/, '')
      end

      # 新增辅助方法
      def scan_for_images_in_path(path)
        return [] unless path && Dir.exist?(path)
        # 只扫描当前目录，不深入子文件夹
        image_extensions = '{png,jpg,jpeg,svg}'
        Dir.glob(File.join(path, "**", "*.#{image_extensions}"), File::FNM_CASEFOLD)
      end
      
      def browse_for_icon_manually
        return unless @current_box_id_for_icon
        chosen_path = UI.openpanel("从其他位置选择一个图标", "", "Image Files|*.png;*.jpg;*.jpeg;*.svg")
        return unless chosen_path
        
        # 读取文件并转换为Data URI，然后调用统一的保存方法
        image_data = File.binread(chosen_path)
        base64_string = Base64.strict_encode64(image_data)
        ext = File.extname(chosen_path).downcase
        mime_type = case ext
                    when '.svg' then 'image/svg+xml'
                    when '.png' then 'image/png'
                    when '.jpg', '.jpeg' then 'image/jpeg'
                    else 'application/octet-stream'
                    end
        base64_uri = "data:#{mime_type};base64,#{base64_string}"
        
        process_and_save_box_icon(base64_uri)
      end
      
      def process_and_save_box_icon(base64_uri)
        unless @current_box_id_for_icon
          puts "  - ERROR: @current_box_id_for_icon is NIL. Aborting."
          return
        end
        puts "  - Target Box ID: #{@current_box_id_for_icon}"
        
        success = @config_manager.set_box_icon(@current_box_id_for_icon, base64_uri)
        
        puts "  - Save to DB was successful? #{success}"
        
        refresh_all_dialogs if success
      end

      def clear_box_icon
        return unless @current_box_id_for_icon
        
        # 1. 从数据库清除图标
        success = @config_manager.clear_box_icon(@current_box_id_for_icon)
        
        # 2. 调用能够刷新所有窗口的通用方法
        refresh_all_dialogs if success
      end

      def merge_toolbar_data(existing_data, new_data)
        merged_map = existing_data.each_with_object({}) { |tb, map| map[tb[:name]] = tb }
        new_data.each do |new_tb|
          merged_map[new_tb[:name]] ||= new_tb
        end
        merged_map.values
      end

      def load_plugins_for_box(box_path, box_manifest)
        # 获取所有沙箱的ID
        all_box_ids = @config_manager.get_display_data.dig(:boxes).select { |_, b| b[:type] == 'sandbox' }.keys
        
        all_box_ids.each do |box_id_sym|
          path = @config_manager.get_box_path(box_id_sym.to_s)
          $LOAD_PATH.unshift(path) unless $LOAD_PATH.include?(path)
        end
        
        (box_manifest[:plugins] || []).each do |plugin_info|
          load_single_plugin(box_path, plugin_info)
        end
      end

      def load_single_plugin(box_path, plugin_info)
        puts "[A] Received plugin_info hash:"
        puts plugin_info.inspect
        
        scripts_to_load = []
        type = plugin_info.dig(:display_info, :type).to_s
        display_info = plugin_info[:display_info] || {}
        
        if type == 'managed'
          puts "  - Type is 'managed'. Looking for :root_items in display_info..."
          scripts_to_load = (display_info[:root_items] || []).select do |item|
            item.end_with?('.rb', '.rbs', '.rbe')
          end
        elsif type == 'loose'
          puts "  - Type is 'loose'. Looking for :loader_script_name in display_info..."
          loader_script = display_info[:loader_script_name]
          scripts_to_load << loader_script if loader_script
        else
           puts "  - Type is unknown or unhandled: '#{type}'"
        end

        puts "[B] Determined scripts to load:"
        puts scripts_to_load.inspect

        scripts_to_load.sort!

        scripts_to_load.each do |item|
          full_loader_path = File.join(box_path, item)
          puts "[C] Attempting to Sketchup.require: #{full_loader_path}"
          next if @loaded_scripts.include?(full_loader_path)
          begin
            if File.exist?(full_loader_path)
              Sketchup.require(full_loader_path)
              @loaded_scripts.add(full_loader_path)
              puts "    - SUCCESS."
            else
              puts "    - FAILED: File does not exist."
            end
          rescue => e
            puts "    - FAILED with error: #{e.message}"
          end
        end
      end

    end
  end
end
