#!/bin/bash

# ============================================================================
# ISO/IMG Writer for SD Card/USB - Refactored Version
# ============================================================================
# This script writes ISO or IMG files to SD cards or USB drives on Linux and macOS.
# Refactored for better maintainability, modularity, and code organization.
# ============================================================================

# --- Configuration Variables ---
# Performance settings (user configurable)
LINUX_USE_OFLAG_DIRECT=true  # Linux: Use oflag=direct? (true/false)
DD_BLOCK_SIZE="128M"          # Block size for dd (e.g., 1M, 4M, 8M, 16M, 64M, 128M)
PV_UPDATE_INTERVAL=5          # pv update interval in seconds
DEFAULT_IMG_PATH="img.img"    # Default image file name

# --- Global Variables ---
PV_INSTALLED=false
img_size=""
img_path=""
disk_name=""

# ============================================================================
# UTILITY FUNCTIONS
# ============================================================================

# Display error message and exit
error_exit() {
    echo "Hata: $1" >&2
    exit 1
}

# Display warning message
warning() {
    echo "Uyarı: $1" >&2
}

# Check if command exists
command_exists() {
    command -v "$1" &> /dev/null
}

# ============================================================================
# OS DETECTION AND DISK LISTING
# ============================================================================

# Detect operating system
detect_os() {
    if [[ "$OSTYPE" == "darwin"* ]]; then
        echo "macos"
    elif [[ "$OSTYPE" == "linux-gnu"* ]]; then
        echo "linux"
    else
        echo "unsupported"
    fi
}

# List available disks based on OS
list_disks() {
    local os_type=$(detect_os)
    
    echo "--------------------------------------------------------------------"
    echo "Kullanılabilir blok aygıtları listeleniyor..."
    echo "--------------------------------------------------------------------"
    
    case "$os_type" in
        "macos")
            echo "macOS Diskleri (diskutil list çıktısı):"
            diskutil list
            echo ""
            echo "macOS'ta disk adını bulmak için (yukarıdaki listeye bakın):"
            echo "1. Hedef diskinizi listeden tanımlayın (örn: /dev/disk6)."
            echo "   Bir bölümü değil (örn: disk6s1 bir bölümdür), *tüm* diskin TANIMLAYICISINA bakın."
            echo "   Diskinizi doğru bir şekilde tanımlamak için BOYUT ve AD bilgilerine dikkat edin."
            ;;
        "linux")
            echo "Linux Diskleri (lsblk -d -o NAME,SIZE,MODEL,VENDOR,TRAN,TYPE,PATH çıktısı):"
            lsblk -d -o NAME,SIZE,MODEL,VENDOR,TRAN,TYPE,PATH
            echo ""
            echo "Linux'ta disk adını bulmak için (yukarıdaki listeye bakın):"
            echo "1. Hedef diskinizi NAME veya PATH sütunundan tanımlayın (örn: /dev/sdb, /dev/nvme0n1)."
            echo "   Bir bölümü değil, tüm disk aygıtını seçtiğinizden emin olun ('lsblk -d' ile bölümler genellikle gösterilmez)."
            echo "   BOYUT, MODEL ve usb, sata, nvme gibi taşıma türüne (TRAN) dikkat edin."
            ;;
        *)
            echo "Desteklenmeyen işletim sistemi: $OSTYPE"
            echo "Diskler otomatik olarak listelenemiyor. Lütfen diskinizi manuel olarak tanımlayın."
            echo "'pv' kuruluysa ilerleme raporlaması yine de çalışabilir."
            ;;
    esac
    echo "--------------------------------------------------------------------"
}

# ============================================================================
# USER INPUT AND VALIDATION
# ============================================================================

# Get disk name from user
get_disk_name() {
    read -p "Yazmak istediğiniz disk adını girin (örn: /dev/disk6 veya /dev/sdb): " disk_name
    
    if [[ -z "$disk_name" ]]; then
        error_exit "Disk adı boş olamaz."
    fi
}

# Suggest raw disk for macOS
suggest_raw_disk() {
    local os_type=$(detect_os)
    
    if [[ "$os_type" == "macos" ]] && [[ "$disk_name" =~ ^/dev/disk([0-9]+)$ ]]; then
        local rdisk_name="/dev/rdisk${BASH_REMATCH[1]}"
        read -p "macOS'ta '$rdisk_name' (raw disk) kullanmak genellikle daha hızlıdır. '$disk_name' yerine '$rdisk_name' kullanılsın mı? (yes/NO): " use_rdisk
        if [[ "$use_rdisk" == "yes" ]]; then
            disk_name="$rdisk_name"
            echo "Raw disk kullanılıyor: $disk_name"
        fi
    fi
}

# Validate disk name format
validate_disk_name() {
    local os_type=$(detect_os)
    
    case "$os_type" in
        "macos")
            if ! [[ "$disk_name" =~ ^/dev/(r?disk)[0-9]+$ ]]; then
                warning "macOS'ta, bir bütün disk için disk adı /dev/diskX veya /dev/rdiskX gibi olmalıdır (örn: /dev/disk6, /dev/rdisk6)."
                warning "Girdiğiniz: '$disk_name'. Lütfen bunun doğru *bütün disk tanımlayıcısı* olduğundan ve bir bölüm olmadığından emin olun."
            fi
            ;;
        "linux")
            if ! [[ "$disk_name" =~ ^/dev/sd[a-z]+$ || \
                    "$disk_name" =~ ^/dev/nvme[0-9]+n[0-9]+$ || \
                    "$disk_name" =~ ^/dev/mmcblk[0-9]+$ || \
                    "$disk_name" =~ ^/dev/xvd[a-z]+$ || \
                    "$disk_name" =~ ^/dev/vd[a-z]+$ ]]; then
                warning "Linux'ta, bir bütün disk için disk adı genellikle /dev/sdx, /dev/nvmeXnY, /dev/mmcblkX, /dev/xvdx veya /dev/vdx gibidir."
                warning "Girdiğiniz: '$disk_name'. Lütfen bunun doğru *bütün disk tanımlayıcısı* olduğundan ve bir bölüm (örn: /dev/sda1) olmadığından emin olun."
            fi
            ;;
    esac
}

# Get and validate image file path
get_image_path() {
    img_path="$DEFAULT_IMG_PATH"
    
    if [[ ! -f "$img_path" ]]; then
        echo "Varsayılan imaj '$DEFAULT_IMG_PATH' geçerli dizinde bulunamadı."
        read -p "Lütfen imaj dosyanızın tam yolunu girin: " custom_img_path
        if [[ ! -f "$custom_img_path" ]]; then
            error_exit "İmaj dosyası '$custom_img_path' bulunamadı."
        fi
        img_path="$custom_img_path"
    fi
    
    echo "Kullanılan imaj dosyası: $img_path"
}

# Get user confirmation for the operation
get_user_confirmation() {
    read -p "'$img_path' dosyasını '$disk_name' diskine yazmak istediğinizden KESİNLİKLE emin misiniz? Bu işlem '$disk_name' üzerindeki TÜM VERİLERİ SİLECEKTİR. Onaylamak için 'EVET' yazın: " confirmation
    if [[ "$confirmation" != "EVET" ]]; then
        echo "İşlem kullanıcı tarafından iptal edildi."
        exit 0
    fi
}

# ============================================================================
# DISK MANAGEMENT
# ============================================================================

# Unmount disk for macOS
unmount_macos_disk() {
    echo "'$disk_name' (macOS) üzerindeki tüm birimlerin bağlantısı kesilmeye çalışılıyor..."
    if ! diskutil unmountDisk "$disk_name"; then
        error_exit "macOS'ta '$disk_name' diskinin bağlantısı kesilemedi. Kullanımda olabilir veya tanımlayıcı yanlış olabilir."
    else
        echo "'$disk_name' (macOS) üzerindeki tüm birimlerin bağlantısı başarıyla kesildi."
    fi
}

# Unmount disk for Linux
unmount_linux_disk() {
    echo "'$disk_name' (Linux) üzerindeki bölümlerin bağlantısı kesilmeye ve takas alanı (swap) devre dışı bırakılmaya çalışılıyor..."
    local parts_to_unmount=$(lsblk -lnro NAME,TYPE,MOUNTPOINT "$disk_name" | awk '$2~/part|lvm|md/ && ($3!="" || $3=="[SWAP]") {print $1}')

    if [[ -n "$parts_to_unmount" ]]; then
        for part_name in $parts_to_unmount; do
            local local_part_path="/dev/$part_name"
            local mount_info=$(lsblk -lnro MOUNTPOINT,TYPE "$local_part_path")
            local current_mountpoint=$(echo "$mount_info" | awk '{print $1}')

            if [[ "$current_mountpoint" == "[SWAP]" ]]; then
                echo "$local_part_path üzerindeki takas alanı devre dışı bırakılıyor..."
                if ! sudo swapoff "$local_part_path"; then
                    error_exit "$local_part_path üzerindeki takas alanı devre dışı bırakılamadı. Lütfen manuel olarak halledin."
                fi
            elif [[ -n "$current_mountpoint" ]] && [[ "$current_mountpoint" != " " ]]; then
                echo "$local_part_path, $current_mountpoint adresinden ayrılıyor..."
                if ! sudo umount "$local_part_path"; then
                    echo "Hata: $local_part_path ayrılamadı. Lütfen manuel olarak ayırıp tekrar deneyin."
                    if command_exists lsof; then
                        echo "$local_part_path veya bağlama noktasını kullanan olası işlemler:"
                        lsof "$current_mountpoint"
                        lsof "$local_part_path"
                    fi
                    exit 1
                fi
            fi
        done
        echo "'$disk_name' üzerindeki bölümlerin bağlantısı başarıyla kesildi ve/veya takas alanı devre dışı bırakıldı."
    else
        echo "'$disk_name' üzerinde ayrılacak aktif bağlı bölüm veya takas alanı bulunamadı."
    fi

    # Check for processes still using the disk
    if command_exists lsof && lsof "$disk_name" &> /dev/null; then
        warning "'lsof', '$disk_name' diskinin hala bazı işlemler tarafından kullanılıyor olabileceğini gösteriyor."
        lsof "$disk_name"
        read -p "'lsof' uyarısına rağmen yazma işlemine devam edilsin mi? (yes/NO): " lsof_continue
        if [[ "$lsof_continue" != "yes" ]]; then
            echo "İşlem 'lsof' uyarısı nedeniyle kullanıcı tarafından iptal edildi."
            exit 1
        fi
    fi
}

# Unmount disk based on OS
unmount_disk() {
    echo "'$disk_name' diski veya bölümlerinin kullanımda/bağlı olup olmadığı kontrol ediliyor..."
    
    local os_type=$(detect_os)
    case "$os_type" in
        "macos")
            unmount_macos_disk
            ;;
        "linux")
            unmount_linux_disk
            ;;
        *)
            warning "Desteklenmeyen işletim sistemi için disk bağlantısı kesilemedi."
            ;;
    esac
}

# ============================================================================
# PV (PIPE VIEWER) MANAGEMENT
# ============================================================================

# Check if pv is installed and get image size
check_pv_and_get_size() {
    if ! command_exists pv; then
        echo ""
        echo "--------------------------------------------------------------------"
        echo "Uyarı: 'pv' (Pipe Viewer) kurulu değil. İlerleme yüzdesi ve ETA gösterilemeyecek."
        echo "'pv' olmadan, sadece temel 'dd' durumu gösterilebilir (bazı Linux sistemlerinde)."
        echo ""
        echo "'pv' kurmak için:"
        local os_type=$(detect_os)
        case "$os_type" in
            "macos")
                echo "  macOS'ta (Homebrew kullanarak): brew install pv"
                ;;
            "linux")
                echo "  Debian/Ubuntu'da: sudo apt-get update && sudo apt-get install pv"
                echo "  Fedora/RHEL'de: sudo dnf install pv  (veya sudo yum install pv)"
                ;;
        esac
        echo "--------------------------------------------------------------------"
        echo ""
        read -p "Detaylı ilerleme olmadan devam etmek istiyor musunuz? (yes/no): " continue_without_pv
        if [[ "$continue_without_pv" != "yes" ]]; then
            echo "Çıkılıyor. Lütfen 'pv' kurup tekrar deneyin."
            exit 1
        fi
        PV_INSTALLED=false
    else
        PV_INSTALLED=true
        # Get image size for pv
        local os_type=$(detect_os)
        if [[ "$os_type" == "macos" ]]; then
            img_size=$(stat -f%z "$img_path")
        else
            img_size=$(stat -c%s "$img_path")
        fi

        if ! [[ "$img_size" =~ ^[0-9]+$ ]] || [[ "$img_size" -eq 0 ]]; then
            error_exit "'$img_path' dosyasının boyutu belirlenemedi veya dosya boş."
        fi
    fi
}

# ============================================================================
# WRITE OPERATIONS
# ============================================================================

# Build dd command based on OS
build_dd_command() {
    local dd_cmd_base="dd of='$disk_name' bs='$DD_BLOCK_SIZE'"
    local dd_oflags=""
    local dd_status_progress=""
    
    local os_type=$(detect_os)
    if [[ "$os_type" == "linux" ]]; then
        if [[ "$LINUX_USE_OFLAG_DIRECT" == true ]]; then
            dd_oflags="oflag=direct"
        fi
        dd_status_progress="status=progress"
        echo "$dd_cmd_base $dd_oflags"
    else
        echo "$dd_cmd_base"
    fi
}

# Write image using pv
write_with_pv() {
    local dd_cmd=$(build_dd_command)
    echo "'pv' ilerleme takibi için kullanılıyor (Güncelleme aralığı: ${PV_UPDATE_INTERVAL}s)."
    
    if ! sudo sh -c "pv -N 'Imaj Yazılıyor' -s \"$img_size\" -petrb -i \"$PV_UPDATE_INTERVAL\" \"$img_path\" | $dd_cmd"; then
        error_exit "'pv | dd' işlemi sırasında hata. Yazma başarısız olmuş veya kesilmiş olabilir."
    fi
}

# Write image using dd only
write_with_dd() {
    echo "Uyarı: 'pv' bulunamadı. İşletim sistemine özgü ilerleme ile 'dd' deneniyor."
    
    local os_type=$(detect_os)
    local dd_cmd=$(build_dd_command)
    
    case "$os_type" in
        "linux")
            echo "Linux'ta 'dd status=progress' kullanılıyor."
            if ! sudo dd if="$img_path" $dd_cmd status=progress; then
                error_exit "'dd' işlemi sırasında hata. Yazma başarısız olmuş veya kesilmiş olabilir."
            fi
            ;;
        "macos")
            echo "macOS'ta 'pv' olmadan, 'dd' sınırlı geri bildirim sağlar."
            echo "Durumu kontrol etmek için Ctrl+T tuşlarına basmayı (veya başka bir terminalde 'sudo pkill -INFO -x dd' çalıştırmayı) deneyebilirsiniz."
            if ! sudo dd if="$img_path" $dd_cmd; then
                error_exit "'dd' işlemi sırasında hata. Yazma başarısız olmuş veya kesilmiş olabilir."
            fi
            ;;
        *)
            echo "Belirli 'dd' ilerlemesi için desteklenmeyen işletim sistemi. Genel 'dd' deneniyor."
            if ! sudo dd if="$img_path" $dd_cmd; then
                error_exit "'dd' işlemi sırasında hata. Yazma başarısız olmuş veya kesilmiş olabilir."
            fi
            ;;
    esac
}

# Perform the write operation
perform_write() {
    echo ""
    echo "'$img_path' imaj dosyası '$disk_name' diskine yazılıyor..."
    echo "Bu işlem biraz zaman alabilir. Lütfen sabırlı olun."
    echo "Blok boyutu: $DD_BLOCK_SIZE"
    local os_type=$(detect_os)
    if [[ "$os_type" == "linux" ]]; then
        echo "Linux için oflag=direct ayarı: $LINUX_USE_OFLAG_DIRECT"
    fi
    echo ""

    if [[ "$PV_INSTALLED" == true ]]; then
        write_with_pv
    else
        write_with_dd
    fi
}

# Sync and finish
sync_and_finish() {
    echo "Tüm verilerin diske yazıldığından emin olunuyor (syncing)..."
    local os_type=$(detect_os)
    if [[ "$os_type" == "macos" ]]; then
        sync
        sync
    else
        sudo sync
    fi
    sleep 3
}

# ============================================================================
# INFORMATION AND HELP
# ============================================================================

# Display completion message
display_completion_message() {
    echo ""
    echo "--------------------------------------------------------------------"
    echo "Yazma işlemi '$disk_name' diskine başarıyla tamamlandı."
    echo "Şimdi diski güvenle çıkarmayı veya kaldırmayı deneyebilirsiniz."
    
    local os_type=$(detect_os)
    case "$os_type" in
        "macos")
            echo "macOS'ta, çıkarmak için Disk İzlencesi'ni veya Finder'ı kullanabilirsiniz."
            echo "Komut satırı (isteğe bağlı, uygunsa): diskutil eject $disk_name"
            ;;
        "linux")
            echo "Linux'ta, komut isteminin geri döndüğünden ve sistem etkinliğinin sona erdiğinden emin olun."
            echo "Sync işleminden sonra fiziksel olarak çıkarmak genellikle yeterlidir veya masaüstü ortamınızın çıkarma seçeneğini kullanın."
            ;;
    esac
    echo "--------------------------------------------------------------------"
}

# Display performance tips
display_performance_tips() {
    echo ""
    echo "--- PERFORMANS İPUÇLARI ---"
    echo "Yazma hızı beklentinizden düşükse şunları deneyebilirsiniz:"
    echo "1. Blok Boyutu ('bs'): Betiğin başındaki 'DD_BLOCK_SIZE' değişkenini değiştirerek farklı blok boyutları (örn: '1M', '8M', '16M', '32M', '64M', '128M') deneyin. Bazı aygıtlar belirli blok boyutlarında daha hızlı çalışır."
    
    local os_type=$(detect_os)
    case "$os_type" in
        "linux")
            echo "2. 'oflag=direct' (Linux): Betiğin başındaki 'LINUX_USE_OFLAG_DIRECT' değişkenini 'false' olarak ayarlayarak işletim sistemi önbelleğini kullanmayı deneyin. Bu, bazı durumlarda hızı artırabilir."
            ;;
        "macos")
            echo "3. Raw Disk ('rdisk') (macOS): Eğer betik size '/dev/rdiskX' kullanmayı önermediyse ve siz '/dev/diskX' girdiyseniz, bir sonraki çalıştırmada '/dev/rdiskX' (örn: /dev/rdisk6) deneyin. Bu genellikle daha hızlıdır."
            ;;
    esac
    
    echo "4. USB Bağlantısı: USB 2.0 portu yerine USB 3.0+ portu kullanın. Kaliteli bir USB kablosu ve doğrudan bilgisayar portu (hub yerine) de fark yaratabilir."
    echo "5. Sistem Yükü: Yazma işlemi sırasında bilgisayarınızda çalışan diğer yoğun I/O işlemleri hızı etkileyebilir."
    echo "6. Hedef Aygıt: Kullandığınız USB bellek, SD kart veya diskin kendi maksimum yazma hızı da bir sınırlayıcı faktördür."
    echo "--------------------------"
}

# Display usage information
display_usage() {
    echo "ISO/IMG Writer for SD Card/USB - Kullanım Bilgisi"
    echo ""
    echo "Bu betik ISO veya IMG dosyalarını SD kartlara veya USB sürücülere yazar."
    echo ""
    echo "Kullanım: $0 [seçenekler]"
    echo ""
    echo "Seçenekler:"
    echo "  -h, --help     Bu yardım mesajını göster"
    echo ""
    echo "Varsayılan olarak 'img.img' dosyasını arar."
    echo "Dosya bulunamazsa, dosya yolunu girmenizi ister."
    echo ""
    echo "Önemli: Bu işlem hedef diskteki TÜM VERİLERİ siler!"
}

# ============================================================================
# MAIN EXECUTION
# ============================================================================

# Main function
main() {
    # Check for help flag
    if [[ "$1" == "-h" || "$1" == "--help" ]]; then
        display_usage
        exit 0
    fi
    
    # Execute main workflow
    list_disks
    get_disk_name
    suggest_raw_disk
    validate_disk_name
    get_image_path
    check_pv_and_get_size
    get_user_confirmation
    unmount_disk
    perform_write
    sync_and_finish
    display_completion_message
    display_performance_tips
}

# Run main function with all arguments
main "$@"