# frozen_string_literal: true
require 'sqlite3'
require 'json'

module InkStone
  module PluginsManager
    class ConfigManager
      attr_reader :root_path, :db_path, :plugins_path, :icon_cache_path, :is_fresh_install

      def initialize
        plugin_root_dir = __dir__
        user_path_config_file = File.join(plugin_root_dir, 'user_path.json')

        custom_root_path = nil
        if File.exist?(user_path_config_file)
          begin
            content = File.read(user_path_config_file, encoding: 'UTF-8')
            json_data = JSON.parse(content, symbolize_names: true) if content && !content.strip.empty?
            custom_root_path = json_data[:custom_root_path] if json_data
          rescue; end
        end

        @root_path = (custom_root_path && Dir.exist?(custom_root_path)) ? custom_root_path : File.join(plugin_root_dir, 'data')
        
        @db_path = File.join(@root_path, 'inkstone_data.db')
        @plugins_path = File.join(@root_path, 'managed_plugins')
        @icon_cache_path = File.join(@plugins_path, ".icon_cache")
        @recovery_file_path = File.join(@root_path, 'inkstone_recovery.json')
        
        ensure_base_directories_exist

        @db = SQLite3::Database.new(@db_path)
        @db.results_as_hash = true

        # --- 分离“创建”和“修复” ---
        @is_fresh_install = false # 初始化默认为 false
        # 1. 确保所有表都存在 (使用 IF NOT EXISTS)
        #    这主要用于全新安装
        _create_tables_if_not_exists
        
        # 2. 修复/升级所有已存在的表
        #    这用于老用户更新，会动态添加缺失的字段
        _perform_schema_healing
        
      end

      def set_box_icon(box_id, base64_uri)
        return false if box_id.nil? || base64_uri.nil?
        
        begin
          puts "  - Preparing to execute SQL UPDATE for box_id: #{box_id}"
          @db.execute("UPDATE boxes SET custom_icon = ? WHERE id = ?", [base64_uri, box_id])
          
          # 检查更改是否生效
          changes = @db.changes
          puts "  - SQL executed. Rows affected: #{changes}"
          
          return changes > 0 # 只有当确实有行被更新时，才返回 true
        rescue => e
          puts "  - ERROR: Database exception: #{e.message}"
          return false
        end
      end

      def update_box_orders_for_tabs(tabs_data)
        return false if tabs_data.nil? || tabs_data.empty?
        
        @db.transaction
        tabs_data.each do |tab_data|
          # 确保键是字符串，因为它们来自前端JS
          tab_id = tab_data['id']
          box_ids = tab_data['box_ids']
          next unless tab_id && box_ids.is_a?(Array)
          
          # 遍历这个标签页下所有 box 的新顺序
          box_ids.each_with_index do |box_id, index|
            # 更新每个 box 的 tab_id 和 display_order
            @db.execute("UPDATE boxes SET tab_id = ?, display_order = ? WHERE id = ?", [tab_id, index, box_id])
          end
        end
        @db.commit
        
        true
      rescue SQLite3::Exception => e
        puts "青砚集: 更新跨标签页排序时发生数据库错误: #{e.message}"
        @db.rollback
        false
      end

      def get_install_record(install_id)
        record = @db.get_first_row("SELECT * FROM install_records WHERE id = ?", install_id)
        return nil unless record
        
        entry = record.transform_keys(&:to_sym)
        
        begin
          entry[:root_items] = JSON.parse(record['root_items'] || '[]')
        rescue JSON::ParserError
          entry[:root_items] = []
        end
        
        final_tracked_loaders = []
        plugin_cache = load_cached_plugins_info
       
        # 只查脚本名，其余动态数据全部从缓存中取
        plugins_static_info = @db.execute("SELECT loader_script_name FROM tracked_plugins WHERE install_id = ?", install_id)
       
        plugins_static_info.each do |static_info|
          loader_script_name = static_info['loader_script_name']
          next unless loader_script_name
       
          cached_dynamic_info = plugin_cache[loader_script_name.to_sym] || {}
       
          cached_name = cached_dynamic_info[:name]
          name_is_registered_inferred = !cached_name.nil? && !cached_name.empty?
       
          plugin_details = {
            loader_script_name: loader_script_name,
            captured_toolbars: cached_dynamic_info[:toolbars] || cached_dynamic_info[:captured_toolbars] || [],
            menu_commands: cached_dynamic_info[:menu_commands] || [],
            icon: cached_dynamic_info[:icon],
            name: cached_dynamic_info[:name],
            author: cached_dynamic_info[:author],
            version: cached_dynamic_info[:version],
            description: cached_dynamic_info[:description],
            associated_folder: cached_dynamic_info[:associated_folder],
            name_is_registered: name_is_registered_inferred
          }
       
          final_tracked_loaders << plugin_details
        end
       
        entry[:tracked_loaders] = final_tracked_loaders
        entry
      end

      def update_shortcut_in_all_collections(old_target_path, new_target_path, new_display_info)
        new_display_info_json = new_display_info.to_json
        @db.execute(
          "UPDATE shortcuts SET target_path = ?, display_info = ? WHERE target_path = ?",
          [new_target_path, new_display_info_json, old_target_path]
        )
      end

      def reconcile_boxes_on_startup!
        needs_rebuild = false
        
        # 1. 检查数据库中记录的沙箱文件夹，删除那些在物理磁盘上已不存在的记录
        sandbox_boxes_in_db = @db.execute("SELECT id FROM boxes WHERE type = 'sandbox'")
        sandbox_boxes_in_db.each do |box_row|
          box_id = box_row['id']
          unless Dir.exist?(get_box_path(box_id))
            @db.execute("DELETE FROM boxes WHERE id = ?", box_id)
            needs_rebuild = true
          end
        end

        # 2. 扫描物理文件夹，为那些没有数据库记录的“孤立”文件夹创建新记录
        Dir.children(@plugins_path).each do |box_id|
          next if box_id.start_with?('.') # 忽略隐藏文件夹如 .icon_cache
          
          full_path = get_box_path(box_id)
          next unless File.directory?(full_path)

          exists_in_db = @db.get_first_value("SELECT COUNT(*) FROM boxes WHERE id = ?", box_id)
          
          if exists_in_db == 0
            # 这是一个未被追踪的文件夹，默认为它创建一个沙箱记录
            puts "青砚集: 发现未追踪的插件包文件夹 '#{box_id}'，正在为其创建数据库记录..."
            name = "新发现的插件包"
            # 将其添加到默认标签页
            @db.execute("INSERT INTO boxes (id, tab_id, name, type, display_order) VALUES (?, 'default', ?, 'sandbox', 999)", [box_id, name])
            needs_rebuild = true
          end
        end
        
        return needs_rebuild
      end

            # 添加所有缺失的方法

      # --- 缓存信息读写 (原 cached_plugin_info.json) ---
      def load_cached_plugins_info
        cache = {}
        @db.execute("SELECT * FROM plugin_cache").each do |row|
          key = row['loader_script_name'].to_sym
          begin
            if row['data'] && !row['data'].strip.empty?
              cache[key] = JSON.parse(row['data'], symbolize_names: true)
            else
              cache[key] = {}
            end
          rescue JSON::ParserError
            cache[key] = {}
          end
        end
        cache
      end

      def save_cached_plugins_info(data)
        @db.execute("DELETE FROM plugin_cache")
        data.each do |key, value|
          begin
            sanitized_key = _sanitize_string(key.to_s)
            puts "  - Caching key: #{sanitized_key}, Value type: #{value.class}"
      
            sanitized_value_json = _sanitize_string(value.to_json)
      
            puts "    Serialized JSON (first 100 chars): #{sanitized_value_json[0..100]}..."
      
            @db.execute(
              "INSERT INTO plugin_cache (loader_script_name, data) VALUES (?, ?)",
              [sanitized_key, sanitized_value_json]
            )
          rescue JSON::GeneratorError => json_err
            puts "  - ERROR: Failed to serialize value for key '#{sanitized_key}' to JSON: #{json_err.message}"
            puts "    Problematic value: #{value.inspect}" # Print the problematic value
          rescue SQLite3::Exception => sql_err
            puts "  - ERROR: SQLite error inserting key '#{sanitized_key}': #{sql_err.message}"
          rescue => e
            puts "  - ERROR: Unexpected error processing key '#{sanitized_key}': #{e.message}"
          end
        end
      end

      # --- 安装记录读写 (原 install_registry.json) ---
      def load_install_registry
        registry = {}
        records = @db.execute("SELECT * FROM install_records")
        
        records.each do |record|
          install_id = record['id']
          entry = record.transform_keys(&:to_sym)
          
          begin
            entry[:root_items] = JSON.parse(record['root_items'] || '[]')
          rescue JSON::ParserError
            entry[:root_items] = []
          end
          
          # 查询关联的 tracked_plugins
          plugins = @db.execute("SELECT * FROM tracked_plugins WHERE install_id = ?", install_id)
          plugins.each do |plugin|
            begin
              plugin['captured_toolbars'] = JSON.parse(plugin['captured_toolbars'] || '[]')
            rescue JSON::ParserError
              plugin['captured_toolbars'] = []
            end
            plugin['name_is_registered'] = plugin['name_is_registered'] == 1
          end
          entry[:tracked_loaders] = plugins.map { |p| p.transform_keys(&:to_sym) }
          
          registry[install_id.to_sym] = entry
        end
        registry
      end

      def reconcile_install_registry!
        # 这个方法用于处理重复记录，逻辑较为复杂，主要是确保每个脚本只有一个最新的安装记录
        # 在新架构下，可以通过 UNIQUE 约束等方式避免，暂时保留一个空方法以兼容调用
      end

      def save_install_registry(data)
        @db.transaction
        @db.execute("DELETE FROM install_records")
        @db.execute("DELETE FROM tracked_plugins")

        data.each do |install_id, entry|
          # --- 1. 写入 install_records ---
          @db.execute(
            "INSERT INTO install_records (id, rbz_name, name, description_short, icon_base64, installed_marketplace_version, installed_at, root_items, source, marketplace_plugin_id) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
            [
              _sanitize_string(install_id.to_s),
              _sanitize_string(entry[:rbz_name]),
              _sanitize_string(entry[:name]),
              _sanitize_string(entry[:description_short]),
              entry[:icon_base64],
              _sanitize_string(entry[:installed_marketplace_version]),
              _sanitize_string(entry[:installed_at]),
              # root_items 通常是数组，这里保持原样逻辑，或按下方逻辑优化
              entry[:root_items].is_a?(Array) ? entry[:root_items].map { |item| _sanitize_string(item) }.to_json : entry[:root_items],
              _sanitize_string(entry[:source]),
              _sanitize_string(entry[:marketplace_plugin_id])
            ]
          )
          
          # --- 2. 写入 tracked_plugins (核心修复区) ---
          (entry[:tracked_loaders] || []).each do |loader|
            # 对工具栏进行类型检查
            tbs_raw = loader[:captured_toolbars]
            tbs_value = tbs_raw.is_a?(Array) ? tbs_raw.map { |item| _sanitize_string(item) }.to_json : tbs_raw

            # 对菜单进行类型检查 (修复 NULL 变 "[]" 和重复转义的问题)
            menu_raw = loader[:menu_commands]
            menu_value = menu_raw.is_a?(Array) ? menu_raw.map { |item| _sanitize_string(item) }.to_json : menu_raw

            @db.execute(
              "INSERT OR REPLACE INTO tracked_plugins (loader_script_name, install_id, captured_toolbars, menu_commands, icon) VALUES (?, ?, ?, ?, ?)",
              [
                _sanitize_string(loader[:loader_script_name]),
                _sanitize_string(install_id.to_s),
                tbs_value,  # 处理后的工具栏数据
                menu_value, # 处理后的菜单数据
                loader[:icon]
              ]
            )
          end
        end
        @db.commit
      end

      # 新增：用于根据脚本名称，更新根目录追踪插件的图标
      def update_tracked_plugin_icon(loader_script_name, new_icon_uri)
        return false unless loader_script_name && new_icon_uri
        
        # 1. 先查询旧图标，避免不必要的数据库写入
        old_icon = @db.get_first_value("SELECT icon FROM tracked_plugins WHERE loader_script_name = ?", loader_script_name)

        # 2. 只有当新图标与旧图标不同时，才执行更新
        if old_icon != new_icon_uri
          puts "     -> 图标 '#{loader_script_name}' 已更改，正在更新数据库..."
          @db.execute("UPDATE tracked_plugins SET icon = ? WHERE loader_script_name = ?", [new_icon_uri, loader_script_name])
          return @db.changes > 0
        end
        
        return true # 图标未变，也视为成功
      end

      # --- 数据清理 (增强版：修复幽灵数据问题) ---
      def verify_and_cleanup_plugin_records!
        plugins_root = Sketchup.find_support_file('Plugins')
        return unless plugins_root && Dir.exist?(plugins_root)

        # 使用事务确保原子性，防止读取到脏数据
        @db.transaction
        
        begin
          # 1. 清理 install_records 和 tracked_plugins
          all_plugins = @db.execute("SELECT id, loader_script_name FROM tracked_plugins")
          plugins_to_delete = []
          
          all_plugins.each do |plugin|
            script_name = plugin['loader_script_name']
            unless File.exist?(File.join(plugins_root, script_name)) || File.exist?(File.join(plugins_root, "#{script_name}!"))
              plugins_to_delete << plugin['id']
            end
          end
          
          unless plugins_to_delete.empty?
            @db.execute("DELETE FROM tracked_plugins WHERE id IN (#{plugins_to_delete.map{'?'}.join(',')})", plugins_to_delete)
          end
          
          @db.execute("DELETE FROM install_records WHERE id NOT IN (SELECT DISTINCT install_id FROM tracked_plugins)")
          
          # 2. 清理 plugin_cache (核心增强)
          all_cache = @db.execute("SELECT loader_script_name FROM plugin_cache")
          cache_to_delete = []
          
          all_cache.each do |cache_entry|
            script_name = cache_entry['loader_script_name']
            # 严格检查：如果文件既不在启用状态，也不在禁用状态，则视为垃圾数据
            # 注意：这里我们只检查文件名，不检查文件夹，因为 plugin_cache 的 Key 就是引导脚本名
            path_enabled = File.join(plugins_root, script_name)
            path_disabled = File.join(plugins_root, "#{script_name}!")
            
            unless File.exist?(path_enabled) || File.exist?(path_disabled)
              cache_to_delete << script_name
            end
          end

          unless cache_to_delete.empty?
            puts "青砚集: GC - 发现并清理 #{cache_to_delete.length} 个无效的缓存条目。"
            # 立即执行删除
            @db.execute("DELETE FROM plugin_cache WHERE loader_script_name IN (#{cache_to_delete.map{'?'}.join(',')})", cache_to_delete)
          end
          
          @db.commit
        rescue => e
          puts "青砚集: 数据清理时发生错误: #{e.message}"
          @db.rollback
        end
      end

      def remove_plugin_entry(box_id, entry_id)
        # 通用条目删除，可以是快捷方式或沙箱内插件
        @db.execute("DELETE FROM shortcuts WHERE id = ? AND box_id = ?", [entry_id, box_id])
        true
      end

      def remove_plugin_entry_by_script_name(box_id, script_name)
        # 这个方法可能需要更复杂的逻辑，暂时留空
        # 暂时可以通过删除所有匹配的快捷方式来实现
        @db.execute("DELETE FROM shortcuts WHERE box_id = ? AND target_path LIKE ?", [box_id, "%/#{script_name}!"])
      end

      def add_plugin_to_box(box_id, plugin_data)
        # 用于向沙箱添加插件记录
        new_id = plugin_data[:id] || SecureRandom.uuid
        
        # --- 核心修正 ---
        # 1. 'type' 字段现在是 display_info 的一部分，不再是独立的列。
        # 2. 'target_path' 列需要一个值，我们使用 rbz_name 作为有意义的占位符。
        # 3. display_info 存储完整的插件元数据 JSON。
        @db.execute(
          "INSERT INTO shortcuts (id, box_id, target_path, display_info, install_id) VALUES (?, ?, ?, ?, ?)",
          [
            new_id, 
            box_id, 
            plugin_data[:rbz_name] || 'N/A', # 使用 rbz_name 作为 target_path
            plugin_data.to_json,             # 将包含 'type' 的完整数据存入 display_info
            nil
          ]
        )
      end

      def update_plugin_in_box(box_id, plugin_id, new_plugin_data)
        # 确保更新时使用原始的ID和type，防止数据错乱
        new_plugin_data[:id] = plugin_id
        new_plugin_data[:type] = 'managed'
        
        # 将整个更新后的插件信息序列化为JSON并存入 display_info 字段
        @db.execute(
          "UPDATE shortcuts SET display_info = ? WHERE id = ? AND box_id = ?",
          [new_plugin_data.to_json, plugin_id, box_id]
        )
        return @db.changes > 0
      end

      def update_sandbox_plugin_details(plugin_id, loader_script_name, live_plugin_info)
        # 核心重构开始
        
        # --- 步骤 1: (修复) 从正确的 'sandbox_plugins' 表中读取数据 ---
        row = @db.get_first_row("SELECT display_info FROM sandbox_plugins WHERE id = ?", plugin_id)
        return false unless row && row['display_info']

        display_info = JSON.parse(row['display_info'], symbolize_names: true) rescue {}
        return false if display_info.empty?

        contained_plugins = display_info[:contained_plugins] || []
        target_plugin = contained_plugins.find { |p| p[:loader_script_name] == loader_script_name }
        return false unless target_plugin

        # --- 步骤 2: (增强) 执行更智能的合并逻辑 ---
        is_changed = false
        live_plugin_info.each do |key, new_value|
          # 将空的字符串视作 nil，以统一处理
          sanitized_new_value = (new_value.is_a?(String) && new_value.empty?) ? nil : new_value
          
          # 获取旧值，如果键不存在则为 nil
          old_value = target_plugin[key]
          
          # 核心条件：只有当新值存在，且与旧值不同时，才进行更新
          if !sanitized_new_value.nil? && sanitized_new_value != old_value
            target_plugin[key] = sanitized_new_value
            is_changed = true
          end
        end

        # --- 步骤 3: (增强) 仅在数据确实发生变化时，才写入数据库 ---
        if is_changed
          puts "     -> 元数据 '#{loader_script_name}' 已更改，正在更新数据库..."
          display_info[:contained_plugins] = contained_plugins
          # (修复) 将更新后的数据写回到正确的 'sandbox_plugins' 表
          @db.execute("UPDATE sandbox_plugins SET display_info = ? WHERE id = ?", [display_info.to_json, plugin_id])
          return @db.changes > 0
        else
          puts "     -> 元数据 '#{loader_script_name}' 是最新的，跳过数据库写入。"
          return true # 即使未写入，操作也视为成功
        end
      end

      # 新增：用于更新沙箱插件包本身的顶层元数据
      def update_sandbox_package_metadata(plugin_id, new_metadata)
        row = @db.get_first_row("SELECT display_info FROM sandbox_plugins WHERE id = ?", plugin_id)
        return false unless row && row['display_info']

        display_info = JSON.parse(row['display_info'], symbolize_names: true) rescue {}
        return false if display_info.empty?

        # 使用 merge! 将新的元数据合并到 display_info 的顶层
        # 这会用新值覆盖旧值，例如更新 :name
        display_info.merge!(new_metadata)

        @db.execute("UPDATE sandbox_plugins SET display_info = ? WHERE id = ?", [display_info.to_json, plugin_id])
        return @db.changes > 0
      end

      # 新增：用于更新沙箱内单个插件的图标
      def update_sandbox_plugin_icon(plugin_id, loader_script_name, new_icon_uri)
        return false unless plugin_id && loader_script_name && new_icon_uri
        
        row = @db.get_first_row("SELECT display_info FROM sandbox_plugins WHERE id = ?", plugin_id)
        return false unless row && row['display_info']

        display_info = JSON.parse(row['display_info'], symbolize_names: true) rescue {}
        return false if display_info.empty?

        contained_plugins = display_info[:contained_plugins] || []
        target_plugin = contained_plugins.find { |p| p[:loader_script_name] == loader_script_name }
        return false unless target_plugin
        
        # 只有当新图标与旧图标不同时，才执行更新
        if target_plugin[:icon] != new_icon_uri
          puts "     -> 图标 '#{loader_script_name}' 已更改，正在更新数据库..."
          target_plugin[:icon] = new_icon_uri
          display_info[:contained_plugins] = contained_plugins
          @db.execute("UPDATE sandbox_plugins SET display_info = ? WHERE id = ?", [display_info.to_json, plugin_id])
          return @db.changes > 0
        end
        
        return true # 图标未变，也视为成功
      end

      def promote_loose_plugin(box_id, script_path, extension_data)
        new_id = SecureRandom.uuid
        # 这是一个散装插件，不是快捷方式
        @db.execute(
          "INSERT INTO shortcuts (id, box_id, type, display_info) VALUES (?, ?, ?, ?)",
          [new_id, box_id, 'loose', extension_data.to_json]
        )
      end
      
      def set_load_on_startup(box_id, value)
        @db.execute("UPDATE boxes SET load_on_startup = ? WHERE id = ?", [value ? 1 : 0, box_id])
      end
      
      # 新增：依赖关系管理
      
      # 获取所有依赖关系映射表
      # @return [Hash] { "Target.rb" => "Dependency.rb" }
      def get_custom_plugin_dependencies
        row = @db.get_first_row("SELECT value FROM settings WHERE key = 'custom_plugin_dependencies'")
        return {} unless row && row['value']
        
        begin
          return JSON.parse(row['value'])
        rescue JSON::ParserError
          return {}
        end
      end

      # 设置或删除某个插件的依赖
      # @param target_script [String] 目标插件脚本名 (e.g. "FredoScale.rb")
      # @param dependency_script [String, nil] 依赖插件脚本名 (e.g. "LibFredo6.rb")。如果为 nil 或空，则删除依赖。
      def set_plugin_dependency(target_script, dependency_script)
        return unless target_script
        
        # 1. 获取当前映射表
        map = get_custom_plugin_dependencies
        
        # 2. 更新或删除
        if dependency_script.nil? || dependency_script.strip.empty?
          map.delete(target_script)
        else
          map[target_script] = dependency_script
        end
        
        # 3. 保存回数据库
        json_str = map.to_json
        @db.execute("INSERT OR REPLACE INTO settings (key, value) VALUES ('custom_plugin_dependencies', ?)", [json_str])
      end
      
      # --- 数据获取 ---
      def get_display_data
        tabs = @db.execute("SELECT * FROM tabs ORDER BY display_order ASC")
        boxes = @db.execute("SELECT * FROM boxes")

        boxes_hash = boxes.map do |box|
          # 从 TEXT 字段反序列化 JSON 数据
          begin
            box['toolbar_order'] = JSON.parse(box['toolbar_order'] || '[]')
          rescue JSON::ParserError
            box['toolbar_order'] = []
          end
          [box['id'].to_sym, box.transform_keys(&:to_sym)]
        end.to_h
        
        tabs.each do |tab|
          box_ids = @db.execute("SELECT id FROM boxes WHERE tab_id = ? ORDER BY display_order ASC", tab['id']).map { |row| row['id'] }
          tab['box_ids'] = box_ids
        end

        {
          tabs: tabs.map { |t| t.transform_keys(&:to_sym) },
          boxes: boxes_hash,
          boxes_array: boxes_hash.values, # 前端某些地方需要数组形式
          settings: load_settings
        }
      end

      def load_settings
        settings = _default_settings # 获取包含默认值的哈希
        
        begin
          @db.execute("SELECT * FROM settings").each do |row|
            key_str = row['key']
            value_str = row['value']
            next unless key_str # 跳过无效的行
      
            key = key_str.to_sym # 转换为 Symbol
      
            # 根据 key 进行类型转换
            if key == :rememberedDialogWidth
              # 尝试将字符串转换为整数
              int_value = value_str.to_i
              # 只有当转换结果大于 0 时才认为是有效的宽度值，否则设为 nil
              settings[key] = (int_value > 0) ? int_value : nil
            elsif value_str == 'true'
              settings[key] = true
            elsif value_str == 'false'
              settings[key] = false
            else
              # 其他设置保持为字符串（或根据需要添加更多类型转换）
              settings[key] = value_str
            end
          end
        rescue SQLite3::Exception => e
          puts "青砚集: 加载设置时发生数据库错误: #{e.message}"
          # 出错时返回默认设置可能更安全
          return _default_settings 
        end
        
        settings # 返回处理后的设置哈希
      end

      def load_box_manifest(box_id)
        # 核心重构开始
        
        box = @db.get_first_row("SELECT * FROM boxes WHERE id = ?", box_id)
        return nil unless box

        plugins = []
        if box['type'] == 'sandbox'
          # --- 如果是插件包，从 sandbox_plugins 表中获取数据 ---
          plugins = get_plugins_for_sandbox(box_id).map { |p| p.transform_keys(&:to_s) }
        else # collection
          # --- 如果是工具集，维持从 shortcuts 表中获取数据 ---
          shortcuts_from_db = @db.execute("SELECT * FROM shortcuts WHERE box_id = ?", box_id)
          shortcuts_from_db.each do |sc|
            begin
              if sc['display_info'] && !sc['display_info'].strip.empty?
                sc['display_info'] = JSON.parse(sc['display_info'], symbolize_names: true)
              else
                sc['display_info'] = {}
              end
            rescue JSON::ParserError
              sc['display_info'] = {}
            end
          end
          plugins = shortcuts_from_db
        end
        
        toolbar_order_data = []
        begin
            toolbar_order_data = JSON.parse(box['toolbar_order'] || '[]')
        rescue JSON::ParserError
            toolbar_order_data = []
        end

        {
          box_id: box['id'],
          box_name: box['name'],
          subtitle: box['subtitle'],
          type: box['type'],
          load_on_startup: box['load_on_startup'] == 1,
          custom_icon: box['custom_icon'],
          toolbar_order: toolbar_order_data,
          plugins: plugins.map { |s| s.transform_keys(&:to_sym) } # 最后统一转成 Symbol 键
        }
        
      end

      def update_plugin_manual_toolbars(loader_name, toolbars)
        # 将数组转为 JSON 字符串存入 tracked_plugins 表
        # 我们根据引导脚本名 (loader_script_name) 作为唯一索引进行更新
        query = "UPDATE tracked_plugins SET captured_toolbars = ? WHERE loader_script_name = ?"
        @db.execute(query, [toolbars.to_json, loader_name])
      end

      # --- 自定义 Tooltip 管理 (JSON 独立存储) ---
      
      def load_custom_tooltips
        # 将文件安全地放置在 toolbars_cache 目录中
        path = File.join(get_toolbars_cache_dir, 'custom_tooltips.json')
        return {} unless File.exist?(path)
        
        begin
          # 解析并返回 Hash（键为 unique_id，值为 custom_name）
          JSON.parse(File.read(path, encoding: 'UTF-8'))
        rescue JSON::ParserError => e
          puts "青砚集 Warning: 读取 custom_tooltips.json 失败 (#{e.message})，返回空记录。"
          {}
        end
      end

      def save_custom_tooltip(unique_id, custom_name)
        return false if unique_id.nil? || unique_id.empty?
        
        path = File.join(get_toolbars_cache_dir, 'custom_tooltips.json')
        tooltips = load_custom_tooltips
        
        # 如果传入的自定义名称为空，则视为“恢复默认”，从 Hash 中剔除该记录
        if custom_name.nil? || custom_name.strip.empty?
          tooltips.delete(unique_id)
        else
          tooltips[unique_id] = custom_name.strip
        end
        
        begin
          File.open(path, 'w:UTF-8') do |f|
            f.write(JSON.pretty_generate(tooltips))
          end
          true
        rescue => e
          puts "青砚集 Error: 保存 custom_tooltips.json 失败: #{e.message}"
          false
        end
      end

      # 1. 获取工具栏缓存的根目录
      # 路径: .../data/managed_plugins/toolbars_cache/
      def get_toolbars_cache_dir
        cache_dir = File.join(@root_path, 'toolbars_cache') 
        Dir.mkdir(cache_dir) unless Dir.exist?(cache_dir)
        cache_dir
      end

      # 2. 生成唯一的缓存文件名 (修改版：支持中文)
      def get_toolbar_cache_path(plugin_filename, toolbar_name)
        # 1. 提取插件名 (去除扩展名)
        p_name = File.basename(plugin_filename, ".*")
        
        # 2. 不再强行去除中文，只替换文件系统非法字符
        # Windows/Mac 文件系统非法字符: \ / : * ? " < > |
        safe_p_name = p_name.gsub(/[\\\/:\*\?"<>\|]/, '_')
        safe_t_name = toolbar_name.gsub(/[\\\/:\*\?"<>\|]/, '_')
        
        # 3. 组合文件名
        # 结果示例: Ink_CAD_Importer__导出CAD.json
        filename = "#{safe_p_name}__#{safe_t_name}.json"
        
        File.join(get_toolbars_cache_dir, filename)
      end

      # 3. 读取单个工具栏缓存
      def read_toolbar_cache(plugin_filename, toolbar_name)
        path = get_toolbar_cache_path(plugin_filename, toolbar_name)
        return nil unless File.exist?(path)
        begin
          JSON.parse(File.read(path, encoding: 'UTF-8'), symbolize_names: true)
        rescue
          nil
        end
      end

      # 4. 保存单个工具栏缓存
      def save_toolbar_cache(plugin_filename, toolbar_name, toolbar_data)
        path = get_toolbar_cache_path(plugin_filename, toolbar_name)
        File.open(path, 'w:UTF-8') { |f| f.write(JSON.pretty_generate(toolbar_data)) }
      end

      # 5. 根据工具栏名称查找归属插件 (恢复 SQL 版本)
      def find_plugin_by_toolbar_name(toolbar_name)
        return nil unless @db && toolbar_name
        
        # 我们需要在 JSON 字符串中查找 "toolbar_name"
        # 这种模糊查询比较耗时，但在此时是必要的
        search_pattern = "%\"#{toolbar_name}\"%"
        
        # 1. 优先查找 tracked_plugins 表 (RBZ 安装的插件)
        begin
          query_root = "SELECT loader_script_name FROM tracked_plugins WHERE captured_toolbars LIKE ?"
          root_result = @db.get_first_row(query_root, search_pattern)
          return root_result[0] if root_result # get_first_row 返回数组或 nil
        rescue => e
          puts "  [DB Error] Failed to search tracked_plugins: #{e.message}"
        end

        # 2. 如果没找到，继续查找 plugin_cache 表 (散装/手动探测的插件)
        begin
          query_cache = "SELECT loader_script_name FROM plugin_cache WHERE data LIKE ?"
          cache_result = @db.get_first_row(query_cache, search_pattern)
          return cache_result[0] if cache_result
        rescue => e
          puts "  [DB Error] Failed to search plugin_cache: #{e.message}"
        end

        # 未找到匹配项
        # 此时可以打印一个警告，因为如果数据库里没记录，懒加载就无法工作
        return nil
      end

      # --- 数据写入 ---
      def save_setting(key, value)
        @db.execute("INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)", [key.to_s, value.to_s])
      end

      def create_tab(name, emoji)
        @db.transaction
        new_id = SecureRandom.uuid
        max_order = @db.get_first_value("SELECT MAX(display_order) FROM tabs") || -1
        @db.execute("INSERT INTO tabs (id, name, emoji, display_order) VALUES (?, ?, ?, ?)", [new_id, name, emoji || '📁', max_order + 1])
        @db.commit
        true
      end
      
      def rename_tab(id, new_name, new_emoji)
        @db.execute("UPDATE tabs SET name = ?, emoji = ? WHERE id = ?", [new_name, new_emoji, id])
        true
      end

      def delete_tab(tab_id)
        # 将此标签页下的所有 box 移动到默认标签页
        @db.execute("UPDATE boxes SET tab_id = 'default' WHERE tab_id = ?", tab_id)
        # 删除此标签页
        @db.execute("DELETE FROM tabs WHERE id = ?", tab_id)
        true
      end

      def delete_tab_and_contents(tab_id)
        # 获取此标签页下的所有 box IDs
        box_ids = @db.execute("SELECT id FROM boxes WHERE tab_id = ?", tab_id).map { |row| row['id'] }
        # 逐个删除 box
        box_ids.each { |id| delete_box(id) }
        # 最后删除标签页
        @db.execute("DELETE FROM tabs WHERE id = ?", tab_id)
        true
      end
      
      def create_collection(name, tab_id, subtitle = nil)
        new_id = SecureRandom.uuid
        @db.transaction
        max_order = @db.get_first_value("SELECT MAX(display_order) FROM boxes WHERE tab_id = ?", tab_id) || -1
      
        # 核心防御性修改
        # 确保 subtitle 变量要么是字符串，要么是明确的 nil
        # （虽然 Ruby 通常会自动处理，但这里显式处理以排除任何意外）
        processed_subtitle = subtitle.is_a?(String) ? subtitle : nil
      
        # 再次确认 SQL 语句 (7 列, 7 '?')
        sql = "INSERT INTO boxes (id, tab_id, name, subtitle, type, display_order, toolbar_order) VALUES (?, ?, ?, ?, ?, ?, ?)"
      
        # 再次确认参数数组 (确保是 7 个元素，使用处理过的 subtitle)
        params = [new_id, tab_id, name, processed_subtitle, 'collection', max_order + 1, '[]']
      
        begin
          # 执行 SQL
          @db.execute(sql, params)
          @db.commit
          return new_id
        rescue SQLite3::Exception => e
          puts "青砚集: 创建 collection 时发生数据库错误: #{e.message}"
          puts "SQL: #{sql}"
          puts "Params: #{params.inspect}" # 打印参数以供调试
          @db.rollback if @db.transaction_active? # 如果出错则回滚
          return nil # 返回 nil 表示失败
        end
      end
     
      def create_sandbox(name, tab_id, subtitle = nil) # <-- 增加 subtitle 参数
        new_id = SecureRandom.uuid
        FileUtils.mkdir_p(get_box_path(new_id))
        @db.transaction
        max_order = @db.get_first_value("SELECT MAX(display_order) FROM boxes WHERE tab_id = ?", tab_id) || -1
        # <-- 在 INSERT 语句中加入 subtitle -->
        @db.execute("INSERT INTO boxes (id, tab_id, name, subtitle, type, display_order, toolbar_order) VALUES (?, ?, ?, ?, ?, ?, ?)", [new_id, tab_id, name, subtitle, 'sandbox', max_order + 1, '[]'])
        @db.commit
        return new_id
      end

      def delete_box(box_id)
        box_data = @db.get_first_row("SELECT * FROM boxes WHERE id = ?", box_id)
        return false unless box_data

        if box_data['type'] == 'sandbox'
          box_path = get_box_path(box_id)
          FileUtils.rm_rf(box_path) if Dir.exist?(box_path)
        end
        
        @db.transaction
        @db.execute("DELETE FROM boxes WHERE id = ?", box_id)
        @db.execute("DELETE FROM shortcuts WHERE box_id = ?", box_id)
        @db.commit
        true
      end
      
      def rename_box(id, new_name, new_subtitle = nil)
        # 准备基础 SQL 语句和参数
        sql = "UPDATE boxes SET name = ?"
        params = [new_name]
      
        # 只有当 new_subtitle 不是 nil 时，才添加 subtitle 的更新部分
        # （注意：如果前端传来空字符串 ""，这里也会更新为空字符串，符合预期）
        unless new_subtitle.nil?
          sql += ", subtitle = ?"
          params << new_subtitle
        end
      
        # 添加 WHERE 子句
        sql += " WHERE id = ?"
        params << id
      
        # 执行 SQL
        @db.execute(sql, params)
        true # 假设成功
      end
      
      def clear_box_icon(box_id)
        @db.execute("UPDATE boxes SET custom_icon = NULL WHERE id = ?", box_id)
        true
      end

      def save_tab_order(ordered_ids)
        @db.transaction
        ordered_ids.each_with_index { |id, index| @db.execute("UPDATE tabs SET display_order = ? WHERE id = ?", [index, id]) }
        @db.commit
      end

      def save_box_order(tab_id, ordered_ids)
        @db.transaction
        ordered_ids.each_with_index { |id, index| @db.execute("UPDATE boxes SET tab_id = ?, display_order = ? WHERE id = ?", [tab_id, index, id]) }
        @db.commit
      end
      
      def move_box_to_tab(box_id, source_tab_id, dest_tab_id)
        @db.execute("UPDATE boxes SET tab_id = ? WHERE id = ?", [dest_tab_id, box_id])
        save_box_order(source_tab_id, []) # 触发源和目标标签页的box_ids重新计算
        save_box_order(dest_tab_id, [])
        true
      end

      def add_shortcut_to_collection(collection_id, shortcut_data)
        new_id = SecureRandom.uuid
        
        # 从传入的 shortcut_data 哈希中提取所需信息
        # target_path 在数据库中只存储文件名，例如 "MyPlugin.rb!"
        target_path_filename = File.basename(shortcut_data[:target_path])
        
        # display_info 需要转换为 JSON 字符串
        display_info_json = (shortcut_data[:display_info] || {}).to_json
        
        # install_id 也从哈希中获取 (对于散装插件引用，此值为 nil)
        install_id = shortcut_data[:install_id]

        @db.execute(
          "INSERT INTO shortcuts (id, box_id, target_path, display_info, install_id) VALUES (?, ?, ?, ?, ?)",
          [new_id, collection_id, target_path_filename, display_info_json, install_id]
        )
        true
      end

      def save_shortcut_display_info(shortcut_id, display_info)
        display_info_json = display_info.to_json
        @db.execute("UPDATE shortcuts SET display_info = ? WHERE id = ?", [display_info_json, shortcut_id])
      end
      
      def remove_shortcut(shortcut_id)
        @db.execute("DELETE FROM shortcuts WHERE id = ?", shortcut_id)
      end
      
      def update_box_manifest(box_id, data)
        # 这是一个通用的保存方法，用于替换旧的 save_box_manifest
        @db.transaction
        save_toolbar_order(box_id, data[:toolbar_order] || [])
        
        # 更新 shortcuts (采用先删后插的简单策略)
        @db.execute("DELETE FROM shortcuts WHERE box_id = ?", box_id)
        (data[:plugins] || []).each do |plugin_data|
          # 根据数据是来自数据库(string key)还是Ruby(symbol key)做适配
          plugin_data = plugin_data.transform_keys(&:to_s)
          
          @db.execute(
            "INSERT INTO shortcuts (id, box_id, type, target_path, display_info, install_id) VALUES (?, ?, ?, ?, ?, ?)",
            [
              plugin_data['id'], box_id, plugin_data['type'], plugin_data['target_path'],
              (plugin_data['display_info'] || {}).to_json, plugin_data['install_id']
            ]
          )
        end
        @db.commit
      end
      
      def cleanup_stale_plugins_for_box(box_id, box_path)
        manifest = load_box_manifest(box_id)
        return false unless manifest
      
        stale_plugins = (manifest[:plugins] || []).select do |p|
          # managed 类型的插件由其他逻辑管理，这里只清理快捷方式和散装插件
          next false if p[:type].to_s == 'managed'
          
          # 快捷方式
          if p[:type].to_s == 'root_shortcut'
            !p[:target_path] || !File.exist?(p[:target_path])
          # 散装插件
          else
            display_info = p[:display_info] || {}
            script_name = (display_info['root_items'] || []).first
            !script_name || !File.exist?(File.join(box_path, script_name))
          end
        end
      
        unless stale_plugins.empty?
          stale_ids = stale_plugins.map { |p| p[:id] }
          toolbars_to_remove = stale_plugins.flat_map { |p| p.dig(:display_info, :toolbars) || [] }.uniq
          
          @db.transaction
          # 批量删除失效的快捷方式/插件记录
          @db.execute("DELETE FROM shortcuts WHERE id IN (#{stale_ids.map{'?'}.join(',')})", stale_ids)
          # 清理工具栏顺序
          remove_toolbars_from_box_order(box_id, toolbars_to_remove)
          @db.commit
          return true
        end
        return false
      end
      
      def save_toolbar_order(box_id, ordered_names)
        toolbar_order_json = ordered_names.to_json
        @db.execute("UPDATE boxes SET toolbar_order = ? WHERE id = ?", [toolbar_order_json, box_id])
      end

      def add_toolbars_to_box_order(box_id, toolbar_names_to_add)
        return if toolbar_names_to_add.empty?
        row = @db.get_first_row("SELECT toolbar_order FROM boxes WHERE id = ?", box_id)
        return unless row
        
        begin
          existing_order = JSON.parse(row['toolbar_order'] || '[]')
        rescue JSON::ParserError
          existing_order = []
        end

        new_order = existing_order | toolbar_names_to_add
        save_toolbar_order(box_id, new_order)
      end

      def remove_toolbars_from_box_order(box_id, toolbar_names_to_remove)
        return if toolbar_names_to_remove.empty?
        row = @db.get_first_row("SELECT toolbar_order FROM boxes WHERE id = ?", box_id)
        return unless row
        
        begin
          existing_order = JSON.parse(row['toolbar_order'] || '[]')
        rescue JSON::ParserError
          existing_order = []
        end
        new_order = existing_order - toolbar_names_to_remove
        save_toolbar_order(box_id, new_order)
      end

      # --- 路径与目录 ---
      def get_box_path(box_id)
        File.join(@plugins_path, box_id.to_s)
      end

      def ensure_base_directories_exist
        FileUtils.mkdir_p(@root_path)
        FileUtils.mkdir_p(@plugins_path)
        FileUtils.mkdir_p(@icon_cache_path)
      end

      def get_reference_count_for_item(item_name, exclude_install_id)
        # 这个方法用于检查某个文件或文件夹（item_name）
        # 在除了当前正要卸载的包（exclude_install_id）之外，
        # 还被多少个其他的已安装包所引用。
      
        # 使用 LIKE 查询来搜索 JSON 字符串
        # 注意：为了避免部分匹配（如 "loader" 匹配 "rgloader"），我们在前后加上了引号
        search_pattern = "%\"#{item_name}\"%"
        
        query = <<-SQL
          SELECT COUNT(*) 
          FROM install_records 
          WHERE id != ? AND root_items LIKE ?
        SQL
        
        count = @db.get_first_value(query, exclude_install_id, search_pattern)
        
        return count
      end

      def add_or_update_sandbox_plugin_record(box_id, plugin_data)
        @db.execute(
          "INSERT OR REPLACE INTO sandbox_plugins (id, box_id, rbz_name, display_info) VALUES (?, ?, ?, ?)",
          [
            plugin_data[:id],
            box_id,
            plugin_data[:rbz_name],
            plugin_data[:display_info].to_json
          ]
        )
        return @db.changes > 0
      end

      def get_plugins_for_sandbox(box_id)
        # 从新表中读取属于特定插件包的所有插件记录
        rows = @db.execute("SELECT * FROM sandbox_plugins WHERE box_id = ?", box_id)
        rows.map do |row|
          display_info = {}
          begin
            if row['display_info'] && !row['display_info'].strip.empty?
              display_info = JSON.parse(row['display_info'], symbolize_names: true)
            end
          rescue JSON::ParserError
            display_info = {}
          end
          {
            id: row['id'],
            rbz_name: row['rbz_name'],
            display_info: display_info
          }
        end
      end
    
      def remove_sandbox_plugin_record(record_id)
        @db.execute("DELETE FROM sandbox_plugins WHERE id = ?", record_id)
        return @db.changes > 0
      end

      # --- 新增：根据 ID 获取单个 sandbox_plugin 记录 ---
      def get_sandbox_plugin_record(record_id)
        row = @db.get_first_row("SELECT * FROM sandbox_plugins WHERE id = ?", record_id)
        return nil unless row
        
        display_info = {}
        begin
          if row['display_info'] && !row['display_info'].strip.empty?
            display_info = JSON.parse(row['display_info'], symbolize_names: true)
          end
        rescue JSON::ParserError
          display_info = {}
        end
        
        {
          id: row['id'],
          box_id: row['box_id'],
          rbz_name: row['rbz_name'],
          display_info: display_info
        }
      end

      def get_script_reference_count(script_name, exclude_install_id)
        # 脚本名称通常直接存在于 root_items JSON 数组中
        # 我们需要精确匹配，避免部分匹配 (如 "loader.rb" 匹配 "rgloader.rb")
        # 搜索模式: `["..., "script_name", ...]` 或 `["script_name", ...]` 或 `[..., "script_name"]`
        # 更简单的 LIKE 模式，依赖于 JSON 中字符串带引号
        search_pattern = "%\"#{script_name}\"%"

        query = <<-SQL
          SELECT COUNT(*)
          FROM install_records
          WHERE id != ? AND root_items LIKE ?
        SQL

        count = @db.get_first_value(query, exclude_install_id, search_pattern)
        return count
      end

      # --- 新增：从 sandbox_plugin 记录中移除单个 contained_plugin ---
      def remove_plugin_from_sandbox_record(record_id, loader_script_name_to_remove)
        # 1. 读取当前的 display_info
        row = @db.get_first_row("SELECT display_info FROM sandbox_plugins WHERE id = ?", record_id)
        return false unless row && row['display_info']
      
        display_info = JSON.parse(row['display_info'], symbolize_names: true) rescue {}
        # --- 健壮性检查：确保 contained_plugins 是数组 ---
        return false if display_info.empty? || !display_info[:contained_plugins].is_a?(Array)
      
        original_count = display_info[:contained_plugins].length
      
        # 2. 从 contained_plugins 数组中移除匹配的项
        display_info[:contained_plugins].reject! { |plugin| plugin[:loader_script_name] == loader_script_name_to_remove }
      
        # 3. 如果数组内容有变化，则更新数据库
        if display_info[:contained_plugins].length < original_count
          begin
            @db.execute("UPDATE sandbox_plugins SET display_info = ? WHERE id = ?", [display_info.to_json, record_id])
            return @db.changes > 0
          rescue SQLite3::Exception => e
            puts "青砚集: 更新沙箱插件记录时发生数据库错误: #{e.message}"
            return false
          end
        else
          puts "青砚集: 在沙箱记录 '#{record_id}' 中未找到要移除的插件 '#{loader_script_name_to_remove}'，或列表未改变。"
          return false # 未找到或未移除
        end
      rescue JSON::ParserError => e
        puts "青砚集: 解析沙箱插件记录 '#{record_id}' 的 display_info 时出错: #{e.message}"
        return false
      rescue => e
        puts "青砚集: 从沙箱记录移除插件时发生意外错误: #{e.message}\n#{e.backtrace.first(3).join("\n")}"
        return false
      end

      # --- 新增：检查插件是否被安装记录追踪 ---
      def is_plugin_tracked?(loader_script_name)
        # 只需要检查 tracked_plugins 表中是否存在该脚本名
        count = @db.get_first_value("SELECT COUNT(*) FROM tracked_plugins WHERE loader_script_name = ?", loader_script_name)
        return count > 0
      end
      
      # --- NEW: API-supporting database query (Scope: Root Plugins ONLY) ---
      # Finds which root plugin owns a specific toolbar name.
      # @param toolbar_name [String] The name of the toolbar to find.
      # @return [String, nil] The loader_script_name, or nil if not found.
      def find_plugin_by_toolbar_name(toolbar_name)
        # We only search root plugins (tracked_plugins table) per user request
        # to avoid sandbox ambiguity.
        
        # We need to find "toolbar_name" inside a JSON array string
        search_pattern = "%\"#{toolbar_name}\"%"
        
        # 1. 优先查找 tracked_plugins 表 (RBZ 安装的插件)
        query_root = "SELECT loader_script_name FROM tracked_plugins WHERE captured_toolbars LIKE ?"
        root_result = @db.get_first_row(query_root, search_pattern)
        
        if root_result
          return root_result['loader_script_name']
        end

        # 2. 如果没找到，继续查找 plugin_cache 表 (散装/手动探测的插件)
        #    注意：plugin_cache 的 data 字段存储了完整的 JSON 信息，
        #    我们在其中搜索是否包含该工具栏名称。
        query_cache = "SELECT loader_script_name FROM plugin_cache WHERE data LIKE ?"
        cache_result = @db.get_first_row(query_cache, search_pattern)

        if cache_result
          return cache_result['loader_script_name']
        end

        # Not found in root plugins
        return nil
      end

      # 原子化更新单条缓存 (防闪退数据丢失专用)
      def update_single_cached_plugin(loader_script_name, data)
        return unless loader_script_name && data
        
        sanitized_key = _sanitize_string(loader_script_name.to_s)
        sanitized_value_json = _sanitize_string(data.to_json)
        
        # 使用 INSERT OR REPLACE，如果存在则更新，不存在则插入
        # 这比先 DELETE 全表再 INSERT 高效且安全无数倍
        @db.execute(
          "INSERT OR REPLACE INTO plugin_cache (loader_script_name, data) VALUES (?, ?)",
          [sanitized_key, sanitized_value_json]
        )
      end

      # 新增：读取单条缓存 (用于合并数据)
      def get_single_cached_plugin_info(loader_script_name)
        return nil unless loader_script_name
        sanitized_key = _sanitize_string(loader_script_name.to_s)
        
        row = @db.get_first_row("SELECT data FROM plugin_cache WHERE loader_script_name = ?", sanitized_key)
        return nil unless row && row['data']
        
        begin
          return JSON.parse(row['data'], symbolize_names: true)
        rescue
          return nil
        end
      end

      # --- 新增：通过脚本名获取已纳管插件的详细信息 ---
      def get_tracked_plugin_info_by_script(loader_script_name)
        # 全面转由 plugin_cache 接管详细数据
        row = @db.get_first_row("SELECT data FROM plugin_cache WHERE loader_script_name = ?", loader_script_name)
        return nil unless row && row['data']
        
        begin
          data = JSON.parse(row['data'], symbolize_names: true)
          return {
            toolbars: data[:toolbars] || data[:captured_toolbars] || [],
            icon: data[:icon],
            menu_commands: data[:menu_commands] || []
          }
        rescue
          return nil
        end
      end

      # =================================================================
      # 将临时检测状态移至 JSON 文件 (防数据库损坏)
      # =================================================================

      # --- 1. 防闪退机制：当前检测标记管理 ---

      def get_crash_marker
        data = _load_recovery_data
        data['crash_marker']
      end

      def set_crash_marker(script_name)
        data = _load_recovery_data
        if script_name.nil?
          data.delete('crash_marker')
        else
          data['crash_marker'] = script_name
        end
        _save_recovery_data(data)
      end

      # --- 2. 待探测列表管理 ---

      def get_pending_detection_list
        data = _load_recovery_data
        # 确保返回的是数组
        list = data['pending_detection_list']
        list.is_a?(Array) ? list : []
      end

      def save_pending_detection_list(list)
        return unless list.is_a?(Array)
        data = _load_recovery_data
        data['pending_detection_list'] = list
        _save_recovery_data(data)
      end

      def clear_pending_detection_list
        data = _load_recovery_data
        data.delete('pending_detection_list')
        
        # 优化：如果清除列表后，文件里也没有崩溃标记和计数了，可以直接删除文件
        if data.empty? || (data.keys - ['accumulated_success_count']).empty?
           # 注意：这里我们不删文件，因为可能还有计数器，留给 reset_accumulated_success_count 去删
        end
        
        _save_recovery_data(data)
      end

      # --- 3. 统计计数器 (用于跨重启累计成功数量) ---

      def get_accumulated_success_count
        data = _load_recovery_data
        data['accumulated_success_count'].to_i # nil.to_i 为 0
      end

      def increment_accumulated_success_count
        data = _load_recovery_data
        current = data['accumulated_success_count'].to_i
        data['accumulated_success_count'] = current + 1
        _save_recovery_data(data)
      end

      def reset_accumulated_success_count
        data = _load_recovery_data
        data.delete('accumulated_success_count')
        
        # 如果文件内容已空（或只剩无关紧要的空键），则彻底删除文件，保持目录整洁
        if data.empty? || data.values.all? { |v| v.nil? || (v.respond_to?(:empty?) && v.empty?) }
          File.delete(@recovery_file_path) if File.exist?(@recovery_file_path)
        else
          _save_recovery_data(data)
        end
      end

      # 合并操作 (计数+移除)，防闪退数据丢失专用
      def mark_plugin_detection_success(script_filename)
        data = _load_recovery_data
        
        # 1. 增加成功计数
        current_count = data['accumulated_success_count'].to_i
        data['accumulated_success_count'] = current_count + 1
        
        # 2. 从待检测列表中移除
        list = data['pending_detection_list']
        if list.is_a?(Array)
          # 兼容 Hash 结构 ({'name'=>...}) 和 String 结构
          list.reject! { |i| (i.is_a?(Hash) ? i['name'] : i) == script_filename }
          data['pending_detection_list'] = list
        end
        
        _save_recovery_data(data)
      end
      
      # 合并版：用于根据脚本名称（带后缀），更新数据库中追踪插件的工具栏列表
      def update_tracked_plugin_toolbars(loader_script_name, new_toolbar_names)
        # 1. 基础验证
        return false unless loader_script_name && new_toolbar_names.is_a?(Array)
      
        begin
          # 2. 获取旧的工具栏数据（注意：loader_script_name 对应数据库的 Key）
          old_json = @db.get_first_value(
            "SELECT captured_toolbars FROM tracked_plugins WHERE loader_script_name = ?", 
            loader_script_name
          )
      
          # 3. 解析旧数据，解析失败则默认为空
          old_toolbar_names = JSON.parse(old_json || '[]') rescue []
      
          # 4. 核心对比：排序后不一致才执行写入（优化 I/O 性能）
          if old_toolbar_names.sort != new_toolbar_names.sort
            puts "    -> [数据库同步] 检测到工具栏变更 '#{loader_script_name}'，正在更新..."
            
            new_json = new_toolbar_names.to_json
            @db.execute(
              "UPDATE tracked_plugins SET captured_toolbars = ? WHERE loader_script_name = ?", 
              [new_json, loader_script_name]
            )
            
            # 返回是否真的修改了行
            return @db.changes > 0
          end
      
          # 如果列表未变，直接返回成功，跳过写入
          true 
        rescue => e
          # 这里的错误日志在处理 process_pending_detections 时极其有用
          puts "[ConfigManager ERROR] 尝试更新插件 '#{loader_script_name}' 的工具栏失败: #{e.message}"
          false
        end
      end

      def update_plugin_manual_data(loader_name, toolbar_names, preview_icons)
        # 1. 如果是 Tracked 插件，更新 SQL 主表
        if is_plugin_tracked?(loader_name)
          puts "    -> [DB] 更新 Tracked 插件 '#{loader_name}' 的工具栏清单..."
          @db.execute(
            "UPDATE tracked_plugins SET captured_toolbars = ? WHERE loader_script_name = ?",
            [toolbar_names.to_json, loader_name]
          )
          
          # 尝试提取第一个图标作为主图标
          if !preview_icons.empty?
            first_tb = preview_icons.keys.first
            first_icon = preview_icons[first_tb].first
            update_tracked_plugin_icon(loader_name, first_icon) if first_icon
          end
        end
      
        # 2. 无论什么插件，统一更新 plugin_cache (确保 UI 能够实时显示)
        cache = load_cached_plugins_info
        key = loader_name.to_sym
        
        if cache.key?(key)
          # 更新缓存中的工具栏和预览图
          cache[key][:toolbars] = toolbar_names
          cache[key][:toolbar_previews] = preview_icons unless preview_icons.empty?
          
          # 同步更新主图标
          if !preview_icons.empty?
            first_tb = preview_icons.keys.first
            first_icon = preview_icons[first_tb].first
            cache[key][:icon] = first_icon if first_icon
          end
          
          save_cached_plugins_info(cache)
          puts "    -> [Cache] 插件 '#{loader_name}' 缓存数据已同步更新。"
        end
      end

      def update_tracked_plugin_metadata(loader_name, toolbars_array, icon_base64, menu_commands_array)
        return false unless loader_name
        
        begin
          # 1. 获取现有数据进行对比
          row = @db.get_first_row("SELECT captured_toolbars, icon FROM tracked_plugins WHERE loader_script_name = ?", loader_name)
          return false unless row # 散装插件可能不在此表中
      
          old_toolbars_json = row[0]
          old_icon = row[1]
          old_menu_json = row[2] # 获取旧的菜单记录

          new_toolbars_json = toolbars_array.to_json
          new_menu_json = menu_commands_array.to_json
      
          # 2. 检查是否有变化 (增加菜单对比)
          old_toolbars = JSON.parse(old_toolbars_json || '[]') rescue []
          old_menus = JSON.parse(old_menu_json || '[]') rescue []
          toolbars_changed = (old_toolbars.sort != toolbars_array.sort)
          icon_changed = (old_icon != icon_base64)
          menu_changed = (old_menus.sort != menu_commands_array.sort)
      
          # 只要三者之一有变化，就触发更新
          if toolbars_changed || icon_changed || menu_changed
            puts "    -> [数据库同步] 插件 '#{loader_name}' 数据有变(T:#{toolbars_changed}|I:#{icon_changed}|M:#{menu_changed})，正在更新..."
            query = "UPDATE tracked_plugins SET captured_toolbars = ?, icon = ?, menu_commands = ? WHERE loader_script_name = ?"
            @db.execute(query, [new_toolbars_json, icon_base64, new_menu_json, loader_name])
            return true
          end
          
          puts "    -> [数据库同步] 插件 '#{loader_name}' 数据未变，跳过更新。"
          true
        rescue => e
          puts "[ConfigManager ERROR] 同步插件元数据失败: #{e.message}"
          false
        end
      end
    
      private

      def _load_recovery_data
        return {} unless File.exist?(@recovery_file_path)
        begin
          content = File.read(@recovery_file_path)
          return {} if content.strip.empty?
          return JSON.parse(content)
        rescue JSON::ParserError
          # 如果文件损坏，视为无数据，这本身就是一种容错
          puts "青砚集: 恢复文件 JSON 格式错误，重置状态。"
          return {}
        rescue => e
          puts "青砚集: 读取恢复文件失败: #{e.message}"
          return {}
        end
      end

      def _save_recovery_data(data)
        require 'fileutils'
        begin
          json_str = JSON.pretty_generate(data)
          temp_path = "#{@recovery_file_path}.tmp"
          
          # 1. 先写入临时文件
          File.write(temp_path, json_str)
          
          # 2. 安全覆盖原文件 (Windows 需要先删除目标)
          if File.exist?(@recovery_file_path) && RUBY_PLATFORM =~ /mswin|mingw/
             File.delete(@recovery_file_path) rescue nil
          end
          
          File.rename(temp_path, @recovery_file_path)
        rescue => e
          puts "青砚集: 写入恢复文件失败: #{e.message}"
        end
      end

      def _sanitize_string(str)
        return "" if str.nil?
        str.to_s.encode('UTF-8', invalid: :replace, undef: :replace, replace: '')
      end

      def _create_tables_if_not_exists
        # 这个方法现在只负责“创建”表，不再处理默认数据
        begin
          puts "青砚集: 正在检查并确保数据库表结构存在..."
          @db.transaction
          
          # 1. 设置表 (改为 IF NOT EXISTS)
          @db.execute("CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY NOT NULL, value TEXT);")

          # 2. 标签页表 (改为 IF NOT EXISTS)
          @db.execute <<-SQL
            CREATE TABLE IF NOT EXISTS tabs (
              id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, emoji TEXT, display_order INTEGER
            );
          SQL

          # 3. 工具箱/插件包信息表 (改为 IF NOT EXISTS)
          #    确保这里的字段与你最新的代码一致 (例如，包含 subtitle)
          @db.execute <<-SQL
            CREATE TABLE IF NOT EXISTS boxes (
              id TEXT PRIMARY KEY NOT NULL,
              tab_id TEXT NOT NULL,
              name TEXT NOT NULL,
              subtitle TEXT, -- 已存在
              type TEXT NOT NULL,
              custom_icon TEXT,
              load_on_startup INTEGER DEFAULT 0,
              toolbar_order TEXT,
              display_order INTEGER,
              FOREIGN KEY(tab_id) REFERENCES tabs(id) ON DELETE CASCADE
            );
          SQL
          
          # 4. 快捷方式引用表 (改为 IF NOT EXISTS)
          @db.execute <<-SQL
            CREATE TABLE IF NOT EXISTS shortcuts (
              id TEXT PRIMARY KEY NOT NULL,
              box_id TEXT NOT NULL,
              target_path TEXT NOT NULL,
              display_info TEXT,
              install_id TEXT,
              FOREIGN KEY(box_id) REFERENCES boxes(id) ON DELETE CASCADE
            );
          SQL
          
          # 5. RBZ 安装记录表 (改为 IF NOT EXISTS)
          @db.execute <<-SQL
            CREATE TABLE IF NOT EXISTS install_records (
              id TEXT PRIMARY KEY NOT NULL,
              rbz_name TEXT,
              name TEXT,
              description_short TEXT,
              icon_base64 TEXT,
              installed_marketplace_version TEXT,
              installed_at TEXT,
              root_items TEXT,
              source TEXT,
              marketplace_plugin_id TEXT
            );
          SQL
          
          # 6. 根目录已追踪插件元数据表 (改为 IF NOT EXISTS)
          #    确保这里的字段与你最新的代码一致 (例如，包含 icon)
          @db.execute <<-SQL
            CREATE TABLE IF NOT EXISTS tracked_plugins (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              install_id TEXT NOT NULL,
              loader_script_name TEXT NOT NULL UNIQUE,
              captured_toolbars TEXT,
              icon TEXT, -- 已存在
              FOREIGN KEY(install_id) REFERENCES install_records(id) ON DELETE CASCADE
            );
          SQL

          # 7. 插件包内插件元数据表 (改为 IF NOT EXISTS)
          @db.execute <<-SQL
            CREATE TABLE IF NOT EXISTS sandbox_plugins (
              id TEXT PRIMARY KEY NOT NULL,
              box_id TEXT NOT NULL,
              rbz_name TEXT,
              display_info TEXT,
              FOREIGN KEY(box_id) REFERENCES boxes(id) ON DELETE CASCADE
            );
          SQL

          # 8. 根目录禁用插件信息缓存表 (改为 IF NOT EXISTS)
          @db.execute <<-SQL
            CREATE TABLE IF NOT EXISTS plugin_cache (
              loader_script_name TEXT PRIMARY KEY NOT NULL,
              data TEXT
            );
          SQL
          
          @db.commit
          puts "青砚集: 数据库表结构检查完毕。"

          # --- 将默认数据插入移到事务之外 ---
          
          # 只有在 settings 为空时才插入默认设置
          settings_count = @db.get_first_value("SELECT COUNT(*) FROM settings")
          if settings_count == 0
            puts "青砚集: 首次安装，正在初始化默认设置..."
            # 标记为全新安装
            @is_fresh_install = true
            @db.transaction
            _default_settings.each { |k, v| save_setting(k, v) }
            @db.commit
          end
          
          # 只有在 tabs 为空时才插入默认标签页
          tabs_count = @db.get_first_value("SELECT COUNT(*) FROM tabs")
          if tabs_count == 0
            puts "青砚集: 首次安装，正在初始化默认标签页..."
            @db.execute("INSERT INTO tabs (id, name, emoji, display_order) VALUES ('default', '默认标签页', '💻', 0)");
          end

        rescue SQLite3::Exception => e
          puts "青砚集: 数据库初始化时发生严重错误: #{e.message}\n#{e.backtrace.join("\n")}"
          @db.rollback if @db.transaction_active?
        end
      end

      def _default_settings
        {
          darkMode: false, sidebarAutoHide: false, sidebarPosition: 'left',
          uiScale: '100%', sandboxModeEnabled: false, showIconLabels: false,
          rememberedDialogWidth: nil,
          tabDisplayMode: 'icon',
          externalApiEnabled: false
        }
      end

      # 负责协调所有数据库结构修复
      def _perform_schema_healing
        puts "青砚集: 正在检查并修复数据库字段..."
        
        # 初始化一个实例变量来缓存 PRAGMA 结果，避免在一次启动中重复查询
        @_schema_info_cache = {}
        
        # --- 在这里添加所有你需要“修复”的字段 ---
        
        # 示例1: 修复 'boxes' 表，确保 'subtitle' 字段存在
        # (因为我在 Ink_controller 和 Ink_config 中都看到了对 subtitle 的使用)
        _add_column_if_not_exists('boxes', 'subtitle', 'TEXT')

        # 示例2: 修复 'tracked_plugins' 表，确保 'icon' 字段存在
        _add_column_if_not_exists('tracked_plugins', 'icon', 'TEXT')

        _add_column_if_not_exists('tracked_plugins', 'menu_commands', 'TEXT')

        # 示例3: (未来) 如果你在 'tabs' 表添加了一个 'color' 字段
        # _add_column_if_not_exists('tabs', 'color', 'TEXT DEFAULT "#FFFFFF"')
        
        # (未来) 如果你在 'install_records' 表添加了 'author' 字段
        # _add_column_if_not_exists('install_records', 'author', 'TEXT')

        # --- 修复检查结束 ---
        
        # 清空缓存，以便下次启动时（如果有）能重新获取最新的
        @_schema_info_cache = nil
        puts "青砚集: 数据库字段修复检查完成。"
      end

      # 辅助方法：检查一个列是否存在于一个表中
      def _column_exists?(table_name, column_name)
        # 1. 优先使用本次启动的缓存
        unless @_schema_info_cache.key?(table_name)
          begin
            # 2. 如果缓存没有，执行 PRAGMA 查询
            @_schema_info_cache[table_name] = @db.execute("PRAGMA table_info(#{table_name})").map { |row| row['name'] }.to_set
          rescue SQLite3::Exception => e
            puts "  [警告] 无法获取表 '#{table_name}' 的信息: #{e.message}"
            @_schema_info_cache[table_name] = Set.new # 出错时存入空集合
          end
        end
        
        # 3. 在缓存的 Set 中快速查找
        @_schema_info_cache[table_name].include?(column_name)
      end

      # 辅助方法：如果列不存在，则添加它
      def _add_column_if_not_exists(table_name, column_name, column_definition)
        # 1. 检查列是否存在
        return if _column_exists?(table_name, column_name)
        
        # 2. 如果不存在，执行 ALTER TABLE
        begin
          puts "  -> [自愈] 正在向表 '#{table_name}' 添加缺失字段: '#{column_name}'..."
          # 注意：ALTER TABLE 不能在事务(transaction)中执行，
          # 这就是为什么我们把它放在 initialize 中，而不是 _create_tables... 方法中
          @db.execute("ALTER TABLE #{table_name} ADD COLUMN #{column_name} #{column_definition}")
          
          # (重要) 清除此表的缓存，以便后续的 _column_exists? 能获取最新结构
          @_schema_info_cache.delete(table_name)
        rescue SQLite3::Exception => e
          puts "  -> [错误] 添加字段 '#{column_name}' 到 '#{table_name}' 失败: #{e.message}"
        end
      end
      
    end
  end
end
