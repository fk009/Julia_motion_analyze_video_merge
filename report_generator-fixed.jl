# report_generator-fixed.jl

# 詳細統計レポート生成システム（修正版）

using Printf, Logging, Dates

# --- 構造体定義 ---
struct HourlyStats
    count::Int
    duration_seconds::Float64
    file_list::Vector{String}
end

# --- メイン関数（create_reportとして呼び出されることもある） ---
function create_report(day_output_dir::AbstractString, date_str::String, daily_original_video_data::Vector, error_statistics::Dict)
    create_detailed_report(day_output_dir, date_str, daily_original_video_data, error_statistics)
end

function create_detailed_report(day_output_dir::AbstractString, date_str::String, daily_original_video_data::Vector, error_statistics::Dict)
    # ディレクトリ存在チェック
    isdir(day_output_dir) || mkpath(day_output_dir)
    
    # 安全なパス生成
    date_str_fixed = replace(date_str, "-" => "")
    report_path = joinpath(day_output_dir, "分離詳細_$date_str_fixed.txt")
    


    # 時間別集計用辞書
    hourly_stats = Dict{Int, HourlyStats}()
    total_original_duration_seconds = 0.0
    total_original_error_files_count = 0
    
    # 元動画の1時間ごとの集計
    for video_info in daily_original_video_data
        if video_info.category == :error
            total_original_error_files_count += 1
            continue
        end
        
        if video_info.duration_seconds > 0.0 && video_info.datetime !== nothing
            hour_of_day = hour(video_info.datetime)
            if !haskey(hourly_stats, hour_of_day)
                hourly_stats[hour_of_day] = HourlyStats(0, 0.0, String[])
            end
            
            old_stats = hourly_stats[hour_of_day]
            hourly_stats[hour_of_day] = HourlyStats(
                old_stats.count + 1,
                old_stats.duration_seconds + video_info.duration_seconds,
                vcat(old_stats.file_list, [basename(video_info.path)])
            )
            
            total_original_duration_seconds += video_info.duration_seconds
        end
    end
    
    # 分類フォルダの統計
    folder_stats = Dict(
        "人物フォルダ" => (count=0, total_time_sec=0.0),
        "その他フォルダ" => (count=0, total_time_sec=0.0),
        "誤検知フォルダ" => (count=0, total_time_sec=0.0),
        "エラーフォルダ" => (count=0, total_time_sec=0.0)
    )
    
    categories_map_to_folder_name = Dict(
        :person => "人物フォルダ",
        :other_motion => "その他フォルダ",
        :subtle_change => "誤検知フォルダ",
        :no_motion => "その他フォルダ",
        :error => "エラーフォルダ"
    )
    
    for target_folder_name in values(unique(values(categories_map_to_folder_name)))
        folder_path = joinpath(day_output_dir, target_folder_name)
        if isdir(folder_path)
            current_folder_files_count = 0
            current_folder_total_sec = 0.0
            
            for f_name in readdir(folder_path)
                if endswith(lowercase(f_name), ".mp4")
                    f_path = joinpath(folder_path, f_name)
                    current_folder_files_count += 1
                    file_duration = get_video_duration(f_path)
                    if file_duration > 0.0
                        current_folder_total_sec += file_duration
                    end
                end
            end
            
            if target_folder_name == "エラーフォルダ"
                folder_stats[target_folder_name] = (count=current_folder_files_count, total_time_sec=0.0)
            else
                folder_stats[target_folder_name] = (count=current_folder_files_count, total_time_sec=current_folder_total_sec)
            end
        end
    end
    
    try
        open(report_path, "w") do io
            write(io, "🎬 分離詳細レポート ($date_str)\n")
            write(io, "="^60 * "\n\n")
            
            write(io, "📊 1. 元動画の1時間ごとの合計撮影統計 (エラーファイルや長さ0を除く):\n")
            write(io, "-"^60 * "\n")
            
            for h = 0:23
                if haskey(hourly_stats, h)
                    stats = hourly_stats[h]
                    total_min = round(stats.duration_seconds / 60, digits=1)
                    @printf(io, "🕐 %02d:00 - %02d:59 時台:\n", h, h)
                    @printf(io, " ├─ ファイル数: %d 本\n", stats.count)
                    @printf(io, " ├─ 合計時間: %.1f 分 (%.1f 秒)\n", total_min, stats.duration_seconds)
                    @printf(io, " └─ 代表ファイル: %s\n", length(stats.file_list) > 0 ? stats.file_list[1] : "なし")
                    write(io, "\n")
                else
                    @printf(io, "🕐 %02d:00 - %02d:59 時台: 撮影なし\n\n", h, h)
                end
            end
            
            total_original_duration_minutes = total_original_duration_seconds / 60
            write(io, @sprintf("📈 2. 元動画の1日の合計撮影時間: %.1f 分 (%.1f 秒)\n", total_original_duration_minutes, total_original_duration_seconds))
            write(io, @sprintf("⚠️ 元動画の処理でエラーと判定されたファイル本数: %d 本\n\n", total_original_error_files_count))
            
            if !isempty(error_statistics)
                write(io, "🚨 3. エラー詳細統計:\n")
                write(io, "-"^40 * "\n")
                for (error_type, count) in error_statistics
                    if error_type == :moov_atom_missing
                        write(io, @sprintf(" ❌ moov atom not found エラー: %d 件\n", count))
                    elseif error_type == :invalid_data
                        write(io, @sprintf(" ⚠️ 無効なデータエラー: %d 件\n", count))
                    elseif error_type == :file_not_found
                        write(io, @sprintf(" 📂 ファイル不存在エラー: %d 件\n", count))
                    elseif error_type == :permission_denied
                        write(io, @sprintf(" 🔒 アクセス権限エラー: %d 件\n", count))
                    else
                        write(io, @sprintf(" ❓ その他のエラー (%s): %d 件\n", error_type, count))
                    end
                end
                write(io, "\n")
            end
            
            write(io, "📁 4. 各分類フォルダの現在の動画本数と合計時間 (処理・結合後):\n")
            write(io, "-"^60 * "\n")
            
            for (folder_display_name, stats) in pairs(folder_stats)
                total_min_folder = round(stats.total_time_sec / 60, digits=1)
                if folder_display_name == "エラーフォルダ"
                    @printf(io, "❌ %s: %d 本\n", folder_display_name, stats.count)
                else
                    @printf(io, "📂 %s: %d 本, 合計 %.1f 分 (%.1f 秒)\n", folder_display_name, stats.count, total_min_folder, stats.total_time_sec)
                end
            end
            
            write(io, "\n" * "="^60 * "\n")
            write(io, "📝 備考:\n")
            write(io, "• 「元動画」は処理前のファイルに基づいた集計です。\n")
            write(io, "• 「各分類フォルダ」は処理・結合後の最終的なフォルダ内のファイルに基づいた集計です。\n")
            write(io, "• 動画の長さ取得に失敗した場合、その動画の時間は0として扱われることがあります。\n")
            write(io, "• moov atom not found エラーは動画ファイルの構造的破損を示します。修復は困難です。\n")
            write(io, "• このレポートはCPU並列処理版動画解析システムで生成されました。\n")
        end
        
        @info "📄 レポートを作成しました: $report_path"
        
    catch e
        @error "レポート作成失敗" exception=(e, catch_backtrace())
        
        # バックアップ方法でレポート作成を試みる
        backup_path = joinpath(tempdir(), "分離詳細_$date_str.txt")
        @warn "代替場所にレポート作成を試みます: $backup_path"
        
        try
            open(backup_path, "w") do io
                write(io, "🎬 分離詳細レポート ($date_str) - バックアップ版\n")
                write(io, "="^60 * "\n\n")
                write(io, "❌ 元のレポート作成に失敗したため、簡易版を作成しました。\n")
                write(io, "📈 元動画の合計: $(length(daily_original_video_data)) 本\n")
                write(io, "⚠️ エラーファイル: $total_original_error_files_count 本\n")
            end
            @info "簡易バックアップレポートを作成しました: $backup_path"
        catch e_backup
            @error "バックアップレポート作成にも失敗しました: $e_backup"
        end
    end
end