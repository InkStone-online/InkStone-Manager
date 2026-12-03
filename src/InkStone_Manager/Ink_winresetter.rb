module InkStone

    module WindowResetter
      
      # --- 平台无关的主方法 ---
      def self.get_active_monitor_bounds
        case RUBY_PLATFORM
        when /darwin/ # macOS
          # macOS 版本没有兼容性问题
          return get_active_monitor_bounds_macos
        when /mingw|mswin/ # Windows
          # 使用根据您的测试结果优化的 Windows 版本
          return get_active_monitor_bounds_windows
        else
          UI.messagebox("不支持的操作系统: #{RUBY_PLATFORM}")
          return nil
        end
      end
    
      # --- Windows 平台方法 (最终修正版 V2.2) ---
      def self.get_active_monitor_bounds_windows
        require 'fiddle'
        require 'fiddle/import'
        user32 = Fiddle.dlopen('user32.dll')
        hwnd = nil

        # --- 使用测试成功的方法：GetForegroundWindow ---
        begin
          get_fg_window = Fiddle::Function.new(
            user32['GetForegroundWindow'],
            [],
            Fiddle::TYPE_LONG
          )
          hwnd = get_fg_window.call()
        rescue => e
          puts "  [异常] 调用 GetForegroundWindow 时发生错误: #{e.message}"
          hwnd = nil
        end
        
        # --- 最终回退方案 ---
        if hwnd.nil? || hwnd == 0
          UI.messagebox("无法获取 SketchUp 主窗口句柄，将使用主屏幕作为备用方案。")
          get_system_metrics = Fiddle::Function.new(user32['GetSystemMetrics'], [Fiddle::TYPE_INT], Fiddle::TYPE_INT)
          sw = get_system_metrics.call(0)
          sh = get_system_metrics.call(1)
          return { x_min: 0, y_min: 0, x_max: sw, y_max: sh }
        end
        
        # --- 获取到句柄后的后续逻辑 ---
        monitor_from_window = Fiddle::Function.new(
          user32['MonitorFromWindow'],
          [Fiddle::TYPE_LONG, Fiddle::TYPE_LONG],
          Fiddle::TYPE_LONG
        )
        hmonitor = monitor_from_window.call(hwnd, 0x00000002)

        monitor_info_size = 40
        lpmi = String.new("\x00" * monitor_info_size, encoding: 'BINARY')
        lpmi[0, 4] = [monitor_info_size].pack('L')

        get_monitor_info = Fiddle::Function.new(
          user32['GetMonitorInfoA'],
          [Fiddle::TYPE_LONG, Fiddle::TYPE_VOIDP],
          Fiddle::TYPE_INT
        )
        
        get_monitor_info.call(hmonitor, Fiddle::Pointer.to_ptr(lpmi))
        
        # 核心修正：修复了内存偏移错误，从 12 改为 20
        # MONITORINFO 结构中 rcWork 的正确偏移量是 20 字节
        rect_work = lpmi[20, 16].unpack('l<l<l<l<') # left, top, right, bottom of rcWork
        
        return { 
          x_min: rect_work[0], 
          y_min: rect_work[1], 
          x_max: rect_work[2], 
          y_max: rect_work[3] 
        }
      end
          
      # --- macOS 平台方法 (最终稳定版 V2.7 - 主屏幕优先) ---
      def self.get_active_monitor_bounds_macos
        begin
          # 经过多次测试，Fiddle 和 System Events 在特定环境下存在兼容性和权限问题。
          # 此最终版本回归到最稳定、兼容性最强的方法：
          # 通过 osascript 直接获取主显示器的边界。
          command = "osascript -e 'tell application \"Finder\" to get bounds of window of desktop'"
          result_str = `#{command}`.strip
          
          # 解析返回的 "0, 0, 1920, 1080" 格式字符串
          parts = result_str.split(',').map(&:to_i)
          
          # 安全检查，确保返回了有效数据
          if parts.length == 4 && parts[2] > 0 && parts[3] > 0
            return {
              x_min: parts[0],
              y_min: parts[1],
              x_max: parts[2],
              y_max: parts[3]
            }
          else
            # 如果命令因权限等问题失败，则触发 rescue
            raise "osascript command returned invalid data: #{result_str}"
          end
        rescue => e
          puts "  [异常] 在 macOS 上获取主屏幕尺寸时发生错误: #{e.message}"
          # 提供一个绝对的备用值，以防万一
          return { x_min: 0, y_min: 0, x_max: 1920, y_max: 1080 }
        end
      end
      
      # 检查坐标是否在屏幕内
      def self.is_position_on_screen?(x, y, bounds)
        margin = 30 
        return x >= bounds[:x_min] && x < (bounds[:x_max] - margin) &&
               y >= bounds[:y_min] && y < (bounds[:y_max] - margin)
      end
  
      # --- 主要执行方法 (现在是跨平台的) ---
      def self.reset_dialog_positions
        puts "开始查找并重置丢失的插件窗口..."
  
        # 获取当前屏幕的可见边界 (现在会自动判断系统)
        screen_bounds = self.get_active_monitor_bounds
        unless screen_bounds
          puts "无法继续，因为未能获取到屏幕尺寸。"
          return
        end
  
        puts "当前主屏幕尺寸: #{screen_bounds[:x_max]} x #{screen_bounds[:y_max]} on #{RUBY_PLATFORM}"
        
        found_count = 0
        reset_count = 0
  
        # 同时遍历新旧两种对话框，增加兼容性
        dialog_classes = []
        dialog_classes << UI::HtmlDialog if defined?(UI::HtmlDialog)
        dialog_classes << UI::WebDialog if defined?(UI::WebDialog)
  
        dialog_classes.each do |dialog_class|
          ObjectSpace.each_object(dialog_class) do |dialog|
            if dialog.visible?
              found_count += 1
              left, top = dialog.get_position
  
              puts "找到一个可见窗口 (#{dialog_class}, 对象ID: #{dialog.object_id}), 当前位置: (#{left}, #{top})"
  
              unless self.is_position_on_screen?(left, top, screen_bounds)
                puts "  -> 位置异常，正在重置..."
                dialog.set_position(100, 100)
                reset_count += 1
              end
            end
          end
        end
        
        if found_count == 0
          UI.messagebox("没有找到当前活动的插件窗口。")
        else
          UI.messagebox("检查完成！\n共找到 #{found_count} 个窗口。\n成功重置了 #{reset_count} 个位置异常的窗口。")
        end
      end
    end
    
end
