# BUILD:REQUIRE_STATEMENTS_START

# BUILD:REQUIRE_STATEMENTS_END

module InkStone
  module PluginsManager
    class DialogManager
      def initialize(controller)
        @controller = controller
        @dialog = nil
      end

      def is_visible?
        @dialog && @dialog.visible?
      end

      def show
        if @dialog && @dialog.visible?
          @dialog.bring_to_front
        else
          create_dialog
          @dialog.show
        end
      end

      def toggle
        if is_visible?
          close
        else
          show
        end
      end

      def close
        @dialog.close if @dialog&.visible?
      end

      def call_js(function_name, *args)
        return unless @dialog&.visible?
        js_args = args.map(&:to_json).join(', ')
        script = "#{function_name}(#{js_args});"
        @dialog.execute_script(script)
      end

      # --- 使用 API 自带的 get_size 方法 ---
      def resize(width_change)
        return unless @dialog && @dialog.visible?
        
        # 1. 直接从对话框对象获取当前的外部尺寸
        current_width, current_height = @dialog.get_size
        
        # 2. 计算新的宽度
        new_width = current_width + width_change.to_i
        
        # 3. 设置新尺寸，保持高度不变
        @dialog.set_size(new_width, current_height)
      end

      # 新增方法：获取宽度
      def get_width
        return 0 unless @dialog && @dialog.visible?
        width, _ = @dialog.get_size
        return width
      end

      # 新增方法：获取高度（set_width需要）
      def get_height
        return 0 unless @dialog && @dialog.visible?
        _, height = @dialog.get_size
        return height
      end

      # 新增方法：设置宽度（保持高度）
      def set_width(target_width)
        return unless @dialog && @dialog.visible? && target_width.is_a?(Numeric) && target_width > 0
        current_height = get_height # 获取当前高度
        @dialog.set_size(target_width.to_i, current_height) # 设置新宽度，保持高度
      end

      private

      def create_dialog
        @dialog = UI::HtmlDialog.new(dialog_options)
        @dialog.set_file(File.join(__dir__, 'ui', 'main_view.html'))
        setup_callbacks
        @dialog.set_on_closed { @dialog = nil }
      end

      def dialog_options
        # 1. 直接从 Controller 获取 ConfigManager 实例
        config_manager = @controller.instance_variable_get(:@config_manager)
        
        # 2. 调用新的、基于数据库的 `load_settings` 方法
        settings = config_manager.load_settings
        
        # 3. 从返回的设置哈希中读取缩放比例
        scale_str = settings[:uiScale] || '100%'
        scale_factor = scale_str.to_s.gsub('%', '').to_f / 100.0
      
        # 2. 定义100%下的基准值
        base_width = Sketchup.version.to_i >= 24 ? 259 : 275
        base_height = 900
        base_min_width = Sketchup.version.to_i >= 24 ? 221 : 237
        base_min_height = Sketchup.version.to_i >= 24 ? 44 : 84
        {
          dialog_title: "青砚集",
          preferences_key: "inkstone_manager_main_dialog_v1", # 使用新的key
          scrollable: false,
          resizable: true,
          width: (base_width * scale_factor).to_i,
          height: (base_height * scale_factor).to_i,
          min_width: (base_min_width * scale_factor).to_i,
          min_height: (base_min_height * scale_factor).to_i,
          style: UI::HtmlDialog::STYLE_DIALOG
        }
      end

      def setup_callbacks
        @dialog.add_action_callback("handleVerticalCollapseToggle") { @controller.handle_vertical_collapse_toggle }
        @dialog.add_action_callback("rememberDialogWidth") { @controller.remember_current_dialog_width }
        @dialog.add_action_callback("restoreDialogWidth") { @controller.restore_remembered_dialog_width }
        @dialog.add_action_callback("clearRememberedWidth") { @controller.clear_remembered_dialog_width }

        @dialog.add_action_callback("getCurrentDialogWidth") { @controller.get_current_dialog_width }
        @dialog.add_action_callback("setDialogWidth") { |_, width| @controller.set_dialog_width(width) }

        @dialog.add_action_callback("onDialogReady") { @controller.on_dialog_ready }
        @dialog.add_action_callback("openSettingsDialog") { @controller.open_settings_dialog }
        @dialog.add_action_callback("manageBox") { |_, box_id| @controller.manage_box(box_id) }
        @dialog.add_action_callback("requestBoxContent") { |_, box_id| @controller.request_box_content(box_id) }
        @dialog.add_action_callback("executeCommand") { |_, id| @controller.execute_captured_command(id) }
        @dialog.add_action_callback("createTab") { |_, data| @controller.create_tab(data) }
        @dialog.add_action_callback("renameTab") { |_, data| @controller.rename_tab(data['id'], data['newName'], data['newEmoji']) }
        @dialog.add_action_callback("deleteTab") { |_, tab_id| @controller.delete_tab(tab_id) }
        @dialog.add_action_callback("deleteTabAndContents") { |_, tab_id| @controller.delete_tab_and_contents(tab_id) }
        @dialog.add_action_callback("saveTabOrder") { |_, ids| @controller.save_tab_order(ids) }
        @dialog.add_action_callback("renameBox") do |_, data|
           # 从 data 中获取 newName 和 newSubtitle
           @controller.rename_box(data['id'], data['newName'], data['newSubtitle']) # <-- 传递 data['newSubtitle']
        end
        @dialog.add_action_callback("deleteBox") { |_, box_id| @controller.delete_box(box_id) }
        @dialog.add_action_callback("setBoxIcon") { |_, box_id| @controller.set_box_icon(box_id) }
        # 新增：处理自定义命令名称的回调
        @dialog.add_action_callback("setCustomCommandName") do |_, data|
          @controller.set_custom_command_name(data)
        end
        # (#) 新增：区分插件集和沙箱的创建回调
        @dialog.add_action_callback("createCollection") { |_, data| @controller.create_collection(data) }
        @dialog.add_action_callback("createSandbox") { |_, data| @controller.create_sandbox(data) }

        # (#) 新增：区分插件集和沙箱的安装回调
        @dialog.add_action_callback("installPluginToSandbox") { |_, box_id| @controller.install_plugin_to_sandbox(box_id) }
        
        # (#) 新增：卸载系统插件的回调 (将在 uninstaller_view 中使用)
        @dialog.add_action_callback("uninstallPluginFromSystem") { |_, install_id| @controller.uninstall_plugin_from_system(install_id) }
        
        # **核心修复**: 确保回调只接收一个`data`参数，与前端调用匹配
        @dialog.add_action_callback("saveBoxOrder") { |_, data| @controller.save_box_order(data) }

        @dialog.add_action_callback("saveToolbarOrder") { |_, data| @controller.save_toolbar_order(data['box_id'], data['toolbar_names']) }
        @dialog.add_action_callback("moveBoxToTab") { |_, data| @controller.move_box_to_tab(data) }
        @dialog.add_action_callback("openInstalledPlugins") { @controller.open_uninstaller_for_installed }
        @dialog.add_action_callback("openAddSystemToolbarDialog") { |_, box_id| @controller.open_add_system_toolbar_dialog(box_id) }
        # --- 使用新的回调名称和参数 ---
        @dialog.add_action_callback("resizeDialog") { |_, width_change| @controller.resize_main_dialog(width_change) }
        @dialog.add_action_callback("saveSidebarAutoHide") { |_, is_enabled| @controller.save_sidebar_autohide_setting(is_enabled) }
        @dialog.add_action_callback("saveSidebarPosition") { |_, position| @controller.save_sidebar_position(position) }
        @dialog.add_action_callback("performDeepSearch") { |_, term| @controller.perform_deep_search(term) }
        @dialog.add_action_callback("updateActiveTabId") { |_, tab_id| @controller.set_active_tab_id(tab_id) }
        
        # --- 极简直装流水线回调 ---
        @dialog.add_action_callback("dropOnSandbox") do |_, data|
          @controller.drop_on_sandbox(data)
        end
        
        # 接收主界面拖拽直装
        @dialog.add_action_callback("dropAction_installDirect") do |_, data| 
          @controller.install_rbz_direct(data) 
        end
        
        # 接收主界面右键按钮的“本地选择安装”
        @dialog.add_action_callback("trigger_local_install_ui") do |_|
          @controller.select_and_install_local_rbz
        end
        # 新增下面两行
        @dialog.add_action_callback("open_about_dialog") { @controller.open_about_dialog }
        @dialog.add_action_callback("open_url") { |_, url| @controller.open_url(url) }
        @dialog.add_action_callback("resetAllWindows") { @controller.reset_all_windows }
        
        # --- 接收标签栏显示模式设置 ---
        @dialog.add_action_callback("saveTabDisplayMode") { |_, mode| @controller.save_tab_display_mode(mode) }
      end
    end

# --- 图标选择器对话框类 (V3 - 前端拉取数据模式) ---
class IconPickerDialog
  def initialize(controller)
    @controller = controller
    @initial_data = nil
  end

  def show(initial_data)
    # 步骤1: 将需要发送的数据暂存起来
    @initial_data = initial_data
    
    # 步骤2: 创建并显示对话框 (此时不发送数据)
    @dialog = create_dialog
    setup_callbacks
    @dialog.show
  end

  private

  def call_js(function_name, *args)
    return unless @dialog&.visible?
    js_args = args.map(&:to_json).join(', ')
    @dialog.execute_script("#{function_name}(#{js_args});")
  end

  def create_dialog
    UI::HtmlDialog.new({
      dialog_title: "从工具栏选择一个图标",
      preferences_key: "inkstone_manager_icon_picker",
      width: 500, height: 400,
      min_width: 400, min_height: 300,
      style: UI::HtmlDialog::STYLE_DIALOG
    })
  end
  
  def setup_callbacks
    @dialog.set_file(File.join(__dir__, 'ui', 'icon_picker_view.html'))
    
    # 添加一个新的回调来响应前端的请求
    @dialog.add_action_callback("onPickerReady") do |_, _|
      # 当收到前端“已准备好”的信号时，才将暂存的数据发送过去
      call_js('app.loadData', @initial_data)
    end
    
    @dialog.add_action_callback("iconSelected") do |_, data_uri|
      puts "  - Received Base64 URI (first 50 chars): #{data_uri[0..50]}..."
      puts "  - Total length: #{data_uri.length}"
      
      @dialog.close
      @controller.send(:process_and_save_box_icon, data_uri)
    end
    @dialog.add_action_callback("browseOther") { @dialog.close; @controller.send(:browse_for_icon_manually) }
    @dialog.add_action_callback("clearIcon") { @dialog.close; @controller.send(:clear_box_icon) }
  end

  # 整个 get_picker_html 方法已被删除
end

# --- 新增的卸载器对话框类 ---
class UninstallerDialog
  def initialize(controller)
    @controller = controller
    @dialog = nil
    @initial_view_to_load = nil
  end

  # 1. 添加这个全新的方法
  def focus_on_item(type, id)
    # 使用一个微小的延迟来确保这个指令在 `show` 方法的指令执行之后再发送
    UI.start_timer(0.1, false) do
      return unless @dialog && @dialog.visible?
      call_js('app.selectView', type, id)
    end
  end

  # 完整替换 show 方法（纯本地默认进入 unified 视图）
  def show(initial_view_or_focus_hash = 'unified')
    # 如果对话框是关闭的，则按正常流程创建并显示
    # onUninstallerReady 回调会负责处理后续的视图定位
    if @dialog.nil? || !@dialog.visible?
      @initial_view_to_load = initial_view_or_focus_hash
      @dialog = create_dialog
      setup_callbacks
      @dialog.show
    else
      # 如果对话框已打开，则直接置顶并发送跳转指令
      @dialog.bring_to_front
      
      # 使用计时器确保指令的稳定性
      UI.start_timer(0, false) do
        focus_info = initial_view_or_focus_hash
        if focus_info.is_a?(Hash)
          # 处理右键“管理”的跳转
          call_js('app.selectView', focus_info[:type], focus_info[:id])
        else 
          # 处理汉堡菜单的跳转
          view_id = initial_view_to_id(focus_info)
          call_js('app.selectView', focus_info, view_id)
        end
      end
    end
  end

  def call_js(function_name, *args)
    return unless @dialog&.visible?
    js_args = args.map(&:to_json).join(', ')
    @dialog.execute_script("#{function_name}(#{js_args});")
  end

  def is_visible?
    @dialog && @dialog.visible?
  end

  def close
    @dialog.close if @dialog&.visible?
  end

  private

  # 辅助方法，根据视图类型名获取其ID
  def initial_view_to_id(view_type)
    return 'unified_view' if view_type == 'unified'
    nil
  end

  # 2. 完整替换 create_dialog 方法
  def create_dialog
    dialog = UI::HtmlDialog.new({
      dialog_title: "青砚集 - 插件管理",
      preferences_key: "inkstone_manager_uninstaller",
      width: 1600, height: 1200,
      min_width: 960, min_height: 640,
      style: UI::HtmlDialog::STYLE_DIALOG
    })

    # 当对话框关闭时，同时通知控制器并清理自身的 @dialog 引用
    dialog.set_on_closed do
      @controller.on_uninstaller_dialog_close
      @dialog = nil
    end

    return dialog
  end

  def setup_callbacks
    @dialog.set_file(File.join(__dir__, 'ui', 'manager_view.html'))
        # 添加一个新的回调，用于响应前端的“就绪”信号
    @dialog.add_action_callback("onUninstallerReady") do |_, _|
      # onUninstallerReady 的逻辑只在对话框首次打开时执行
      @controller.request_manager_data
      
      if @initial_view_to_load
        if @initial_view_to_load.is_a?(Hash)
          call_js('app.selectView', @initial_view_to_load[:type], @initial_view_to_load[:id])
        else # 是字符串
          view_id = initial_view_to_id(@initial_view_to_load)
          call_js('app.selectView', @initial_view_to_load, view_id)
        end
      end
    end
    @dialog.add_action_callback("openSettingsDialog") { @controller.open_settings_dialog }
    @dialog.add_action_callback("createTab") { |_, data| @controller.create_tab(data) }
    @dialog.add_action_callback("renameTab") { |_, data| @controller.rename_tab(data['id'], data['newName'], data['newEmoji']) }
    @dialog.add_action_callback("deleteTab") { |_, tab_id| @controller.delete_tab(tab_id) }
    @dialog.add_action_callback("deleteTabAndContents") { |_, tab_id| @controller.delete_tab_and_contents(tab_id) }
    @dialog.add_action_callback("updateBoxOrdersAfterDrag") { |_, data| @controller.update_box_orders_after_drag(data) }
    @dialog.add_action_callback("saveTabOrder") { |_, ids| @controller.save_tab_order(ids) }
    @dialog.add_action_callback("saveBoxOrder") { |_, data| @controller.save_box_order(data) }
    @dialog.add_action_callback("saveToolbarOrder") { |_, data| @controller.save_toolbar_order(data['box_id'], data['toolbar_names']) }
    @dialog.add_action_callback("moveBoxToTab") { |_, data| @controller.move_box_to_tab(data) }

    @dialog.add_action_callback("onDialogReady") { } # 初始数据由Ruby主动发送
    @dialog.add_action_callback("request_manager_data") { @controller.request_manager_data }
    # 1. 请求聚合后的“统一插件视图”数据
    @dialog.add_action_callback("requestUnifiedPluginView") { @controller.request_unified_plugin_view }

    # 新增：容量检测请求回调
    @dialog.add_action_callback("requestPluginSizes") do |_, targets|
      @controller.send(:request_plugin_sizes, targets)
    end

    # 新增：单插件容量请求回调
    @dialog.add_action_callback("requestSinglePluginSize") do |_, data|
      @controller.send(:request_single_plugin_size, data)
    end

    # 新增：单插件工具栏收纳信息懒加载回调
    @dialog.add_action_callback("requestSinglePluginUsage") do |_, data|
      @controller.send(:request_single_plugin_usage, data)
    end

    # 新增：全局探测工具栏收纳信息回调
    @dialog.add_action_callback("requestAllPluginsUsage") do |_, _|
      @controller.send(:request_all_plugins_usage)
    end
    
    # 2. 请求指定“插件集”的详细内容
    # 接收前端关于是否需要全量图鉴的信号
    @dialog.add_action_callback("requestCollectionDetails") do |_, collection_id, need_pool|
      # 默认 fallback 为 true，防止出错
      need_pool = need_pool.nil? ? true : need_pool
      @controller.request_collection_details(collection_id, need_pool)
    end

    # 3. 请求指定“沙箱”的详细内容 (复用旧方法)
    @dialog.add_action_callback("requestSandboxDetails") { |_, sandbox_id| @controller.request_uninstallable_items(sandbox_id) }
    
    # 4. 卸载功能
    @dialog.add_action_callback("uninstallRbzPackage") { |_, install_id| @controller.uninstall_rbz_package(install_id) }
    @dialog.add_action_callback("uninstallSinglePluginFromRbz") { |_, data| @controller.uninstall_single_plugin_from_rbz(data['install_id'], data['loader_script_name']) }
    @dialog.add_action_callback("uninstallLoosePlugin") { |_, script_path| @controller.uninstall_loose_plugin(script_path) }
    
    # 5. “插件集”管理功能
    @dialog.add_action_callback("removeReferenceFromCollection") { |_, data| @controller.remove_reference_from_collection(data['collection_id'], data['shortcut_id']) }
    # "调整工具栏" 将复用已有的 openAddSystemToolbarDialog 回调
    @dialog.add_action_callback("request_uninstallable_items") { |_, box_id| @controller.request_uninstallable_items(box_id) }
    @dialog.add_action_callback("uninstall_managed_plugin") { |_, box_id, id| @controller.uninstall_managed_plugin(box_id, id) }
    @dialog.add_action_callback("uninstall_loose_plugin") { |_, box_id, path| @controller.uninstall_loose_plugin(box_id, path) }
    @dialog.add_action_callback("set_load_on_startup") { |_, box_id, value| @controller.set_load_on_startup(box_id, value) }
    @dialog.add_action_callback("request_root_plugins") { @controller.request_root_plugins }
    
    @dialog.add_action_callback("toggle_root_plugin_enabled") do |_, script_path, is_enabled|
      @controller.toggle_root_plugin_enabled(script_path, is_enabled)
    end
    
    @dialog.add_action_callback("locate_root_plugin") do |_, paths|
      @controller.locate_root_plugin(paths)
    end

    @dialog.add_action_callback("open_plugins_root_folder") { @controller.open_plugins_root_folder }
    @dialog.add_action_callback("open_sandbox_folder") { |_, box_id| @controller.open_sandbox_folder(box_id) }
    @dialog.add_action_callback("move_managed_plugin_to_root") { |_, box_id, install_id| @controller.move_managed_plugin_to_root(box_id, install_id) }
    @dialog.add_action_callback("move_root_plugin_to_box") { |_, script_path, box_id| @controller.move_root_plugin_to_box(script_path, box_id) }
    @dialog.add_action_callback("move_loose_plugin_to_root") { |_, box_id, script_path| @controller.move_loose_plugin_to_root(box_id, script_path) }
    @dialog.add_action_callback("openAddSystemToolbarDialog") { |_, box_id| @controller.open_add_system_toolbar_dialog(box_id) }
    @dialog.add_action_callback("delete_shortcut") { |_, box_id, shortcut_id| @controller.delete_shortcut(box_id, shortcut_id) }
    @dialog.add_action_callback("updateSystemToolbarsInBox") { |_, data| @controller.update_system_toolbars_in_box(data['box_id'], data['changes']) }

    @dialog.add_action_callback("move_rbz_package_from_sandbox_to_root") { |_, data| @controller.move_rbz_package_from_sandbox_to_root(data['sandbox_id'], data['plugin_id']) }
    @dialog.add_action_callback("uninstall_single_plugin_from_sandbox") do |action_context, data|
      # 明确地只将第二个参数 data 传递给控制器方法
      @controller.uninstall_single_plugin_from_sandbox(data)
    end
    @dialog.add_action_callback("create_root_shortcut_in_box") { |_, data| @controller.create_root_shortcut_in_box(data) }
    @dialog.add_action_callback("temporarily_load_sandbox_plugin") { |_, data| @controller.temporarily_load_sandbox_plugin(data) }
    @dialog.add_action_callback("delete_untracked_sandbox_plugin") { |_, data| @controller.delete_untracked_sandbox_plugin(data) }
    @dialog.add_action_callback("renameBox") do |_, data|
       @controller.rename_box(data['id'], data['newName'], data['newSubtitle']) # <-- 传递 data['newSubtitle']
    end
    @dialog.add_action_callback("open_url") { |_, url| @controller.open_url(url) }
    @dialog.add_action_callback("deleteBox") { |_, box_id| @controller.delete_box(box_id) }
    @dialog.add_action_callback("installPluginToSandbox") { |_, box_id| @controller.install_plugin_to_sandbox(box_id) }
    @dialog.add_action_callback("schedulePluginsForDetection") { |_, paths| @controller.schedule_plugins_for_detection(paths) }

    @dialog.add_action_callback("batchScheduleUntrackedPlugins") { |_, paths| @controller.batch_schedule_untracked_plugins(paths) }

    # 新增：为穿梭框面板准备的静默和移除接口
    @dialog.add_action_callback("schedulePluginsForDetectionSilent") { |_, paths| @controller.schedule_plugins_for_detection(paths, suppress_prompt: true) }
    @dialog.add_action_callback("removeFromDetectionQueue") { |_, name| @controller.remove_from_detection_queue(name) }
    @dialog.add_action_callback("clearDetectionQueue") { @controller.clear_detection_queue }

    @dialog.add_action_callback("addPluginToCollectionSmart") { |_, data| @controller.add_plugin_to_collection_smart(data) }
    @dialog.add_action_callback("setPluginDependency") { |_, target, dep| @controller.set_plugin_dependency(target, dep) }
    @dialog.add_action_callback("requestAllSystemToolbars") do |_, _|
      @controller.request_all_system_toolbars
    end

    @dialog.add_action_callback("createInkWorkflow") do |_, data|
      data['from_manager'] = true
      @controller.create_ink_workflow(data)
      @controller.request_collection_details(data['box_id'], true)
    end
    
    @dialog.add_action_callback("saveManualToolbarMapping") do |_, data|
      # data 会包含前端传来的 { loader_name: 'xxx', toolbars: ['...'] }
      @controller.save_manual_toolbar_mapping(data)
    end

    @dialog.add_action_callback("triggerImmediateDetection") do |action_context, payload|
      # ❌ 错误写法：Controller.trigger_immediate_detection(payload)
      # ✅ 正确写法：使用当前对话框管理器持有的控制器实例
      @controller.trigger_immediate_detection(payload)
    end
    # 接收管理面板底部按钮的“本地选择安装”
    @dialog.add_action_callback("trigger_local_install_ui") do |_|
      @controller.select_and_install_local_rbz
    end

    # 接收管理面板拖拽直装
    @dialog.add_action_callback("install_rbz_direct") do |_, data|
      @controller.install_rbz_direct(data)
    end
    @dialog.add_action_callback("temporarilyLoadPluginToMemory") do |action_context, params|
      script_path = params['script_path']
      loader_name = params['loader_script_name'] || File.basename(script_path)
      
      begin
        # 1. 尝试执行加载
        @controller.require_with_dependency_support(script_path, loader_name)
      rescue => e
        puts "[青砚集] 临时加载遇到异常: #{e.message}"
      end

      # 2. 无论上面是否报错，强制进行一次真实的内存嗅探！
      # （使用 .send 绕过 private 限制调用嗅探方法）
      is_really_loaded = @controller.send(:_is_plugin_loaded_in_memory?, loader_name)
      
      if is_really_loaded
        puts "[青砚集] 真实状态：加载成功 (#{loader_name})"
      else
        puts "[青砚集] 真实状态：加载失败 (#{loader_name})"
      end

      # 3. 将真实状态推送回前端 Vue 进行 UI 渲染
      js_command = "if (typeof app !== 'undefined' && app.updatePluginMemoryStatus) { app.updatePluginMemoryStatus('#{loader_name}', #{is_really_loaded ? 'true' : 'false'}); }"
      @dialog.execute_script(js_command)
    end
  end
end

# --- 新增的“添加系统工具栏”对话框类 ---
class AddSystemToolbarDialog
  def initialize(controller)
    @controller = controller
    @dialog = nil
    # 新增一个实例变量来暂存数据
    @initial_data_cache = nil
  end

  # [新增] 检查对话框是否可见
  def is_visible?
    @dialog && @dialog.visible?
  end

  # [新增] 仅更新设置并刷新前端 (用于主题切换)
  def update_settings(new_settings)
    return unless is_visible? && @initial_data_cache
    
    # 1. 更新缓存中的设置部分
    @initial_data_cache[:settings] = new_settings
    
    # 2. 调用前端的 loadInitialData (前端代码已包含主题切换逻辑)
    call_js('app.loadInitialData', @initial_data_cache)
  end

  def show(initial_data)
    # 1. 暂存数据 (供 onReady 使用)
    @initial_data_cache = initial_data
    
    if @dialog && @dialog.visible?
      # --- 情况 A: 对话框已打开 ---
      # 直接置顶，并发送数据更新 (页面不刷新，保持滚动条)
      @dialog.bring_to_front
      call_js('app.loadInitialData', initial_data)
    else
      # --- 情况 B: 对话框未打开 ---
      # 创建对话框，绑定回调，加载页面
      @dialog = create_dialog
      setup_callbacks(initial_data[:box_id])
      @dialog.show
    end
  end

  def call_js(function_name, *args)
    return unless @dialog&.visible?
    js_args = args.map(&:to_json).join(', ')
    @dialog.execute_script("#{function_name}(#{js_args});")
  end

  private

  def create_dialog
    UI::HtmlDialog.new({
      dialog_title: "青砚集 - 调整工具栏",
      preferences_key: "inkstone_manager_add_toolbar",
      width: 680, height: 860,
      min_width: 680, min_height: 860,
      style: UI::HtmlDialog::STYLE_DIALOG
    })
  end
  
  def setup_callbacks(box_id)
    @dialog.set_file(File.join(__dir__, 'ui', 'add_toolbar_view.html'))
    
    # 增加一个新的 onReady 回调
    @dialog.add_action_callback("onAddToolbarDialogReady") do |_, _|
      # 当收到前端“已准备好”的信号时，才将暂存的数据发送过去
      if @initial_data_cache
        call_js('app.loadInitialData', @initial_data_cache)
      end
    end

    @dialog.add_action_callback("createInkWorkflow") do |_, data|
      @controller.create_ink_workflow(data)
    end

    @dialog.add_action_callback("updateSystemToolbars") do |_, changes|
      @controller.update_system_toolbars_in_box(box_id, changes)
      @dialog.close
    end
    @dialog.add_action_callback("cancelAddSystemToolbars") { @dialog.close }
    # 确保参数顺序是：占位符, box_id, script_path, is_enabling
    # 注意：box_id 参数虽然前端传了，但我们现在不需要用了，保留着占位即可
    # 增加了一个参数: need_refresh
    @dialog.add_action_callback("togglePluginFromToolbarDialog") do |_, box_id, script_path, is_enabling, need_refresh|
          
      # 1. 执行切换
      @controller.toggle_root_plugin_enabled(script_path, is_enabling, suppress_prompt: true)
      
      # 2. 根据前端指示决定是否刷新
      if need_refresh
        # 如果前端说需要刷新（比如为了获取新图标），则执行完整的重新加载
        @controller.open_add_system_toolbar_dialog(box_id)
      else
        # 否则什么都不做，相信前端的乐观更新
        puts "Skipping UI refresh as requested by frontend."
      end
    end
  end
end

class SettingsDialog
  def initialize(controller)
    @controller = controller
    @dialog = nil
  end

  def is_visible?
    @dialog && @dialog.visible?
  end

  def bring_to_front
    @dialog&.bring_to_front
  end

  def show
    @dialog = create_dialog
    setup_callbacks
    @dialog.show
    # (移除了 UI.start_timer 和 call_js 调用)
  end

  def call_js(function_name, *args)
    return unless @dialog&.visible?
    js_args = args.map(&:to_json).join(', ')
    @dialog.execute_script("#{function_name}(#{js_args});")
  end

  private

  def create_dialog
    dialog = UI::HtmlDialog.new({
      dialog_title: "青砚集 - 设置",
      preferences_key: "inkstone_manager_settings",
      width: 580, height: 1010,
      resizable: false,
      style: UI::HtmlDialog::STYLE_DIALOG
    })
    # 当对话框关闭时，通知控制器刷新主界面
    dialog.set_on_closed { @controller.send(:refresh_all_dialogs) }
    dialog
  end

  def setup_callbacks
    @dialog.set_file(File.join(__dir__, 'ui', 'settings_view.html'))

    @dialog.add_action_callback("onSettingsDialogReady") do
      settings_data = @controller.instance_variable_get(:@config_manager).load_settings
      settings_data[:plugins_path] = Sketchup.find_support_file('Plugins')
      call_js('app.loadInitialData', { settings: settings_data })
    end
    # 使用统一的保存设置回调
    @dialog.add_action_callback("saveSetting") { |_, data| @controller.save_setting(data) }

    # 插件目录与数据检查回调
    @dialog.add_action_callback("open_plugins_root_folder") { @controller.open_plugins_root_folder }
    @dialog.add_action_callback("executeCleanReferences") { @controller.execute_clean_references }
    @dialog.add_action_callback("scheduleAllPluginsForDetection") { @controller.schedule_all_plugins_for_detection }
    @dialog.add_action_callback("scheduleLoadTest") { @controller.schedule_load_test }
  end
end

  end
end
