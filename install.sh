#!/bin/bash

# FunPay Auto Installer with SQLite Database
# Устанавливает сайт каталога товаров FunPay на Ubuntu с доменом, SSL и базой данных

set -e

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Функции для вывода
print_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

print_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Проверка прав root
check_root() {
    if [[ $EUID -ne 0 ]]; then
        print_error "Этот скрипт должен быть запущен с правами root"
        exit 1
    fi
}

# Проверка системы
check_os() {
    if ! [[ -f /etc/os-release ]]; then
        print_error "Не удалось определить операционную систему"
        exit 1
    fi
    
    source /etc/os-release
    if [[ "$ID" != "ubuntu" ]]; then
        print_error "Этот скрипт предназначен только для Ubuntu"
        exit 1
    fi
}

# Получение параметров
get_parameters() {
    print_info "Настройка параметров установки"
    
    # Домен
    if [[ -z "$1" ]]; then
        read -p "Введите доменное имя (например: funpay.example.com): " DOMAIN
    else
        DOMAIN="$1"
    fi
    
    if [[ -z "$DOMAIN" ]]; then
        print_error "Домен не может быть пустым"
        exit 1
    fi
    
    # Email для Let's Encrypt
    read -p "Введите email для сертификатов SSL (или оставьте пустым): " EMAIL
    if [[ -z "$EMAIL" ]]; then
        EMAIL="admin@$DOMAIN"
    fi
    
    # Порт
    PORT=80
    
    # Путь установки
    INSTALL_PATH="/var/www/funpay"
    
    # Путь к базе данных
    DB_PATH="$INSTALL_PATH/data/funpay.db"
    
    # GitHub репозиторий для HTML файла
    read -p "Введите URL raw HTML файла с GitHub (или оставьте пустым для использования встроенного): " GITHUB_HTML_URL
}

# Обновление системы
update_system() {
    print_info "Обновление системы..."
    apt update
    apt upgrade -y
}

# Установка зависимостей
install_dependencies() {
    print_info "Установка зависимостей..."
    apt install -y curl wget git nginx certbot python3-certbot-nginx sqlite3 python3-pip
    
    # Установка Python зависимостей для работы с базой данных
    pip3 install flask flask-cors
}

# Создание структуры директорий
create_directories() {
    print_info "Создание структуры директорий..."
    mkdir -p "$INSTALL_PATH"
    mkdir -p "$INSTALL_PATH/data"
    mkdir -p "$INSTALL_PATH/api"
    mkdir -p "/etc/nginx/sites-available"
    mkdir -p "/etc/nginx/sites-enabled"
}

# Создание базы данных
create_database() {
    print_info "Создание базы данных SQLite..."
    
    # Создаем базу данных и таблицы
    sqlite3 "$DB_PATH" << 'EOF'
CREATE TABLE IF NOT EXISTS products (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    game TEXT NOT NULL,
    category TEXT NOT NULL,
    name TEXT NOT NULL,
    description_ru TEXT,
    description_en TEXT,
    price REAL NOT NULL,
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP,
    updated_at DATETIME DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE IF NOT EXISTS games (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT UNIQUE NOT NULL,
    categories TEXT,
    created_at DATETIME DEFAULT CURRENT_TIMESTAMP
);

-- Вставляем данные об играх и категориях из файла funpay.txt
INSERT OR IGNORE INTO games (name, categories) VALUES 
('Minecraft', 'Аккаунты,Ключи,Minecoins,Валюта,Донат,Предметы,Плащи,Услуги,Game Pass,Конфиги,Гайды,Ресурс-паки,Twitch Drops,Прочее'),
('Steam', 'Пополнение,Аккаунты с играми,Ключи,Подарки (Gifts),Предметы,Услуги,Очки,Оффлайн активации,Смена региона'),
('Abyss of Dungeons', 'Аккаунты,Донат,Предметы,Услуги,Прочее'),
('Acrobat', 'Аккаунты,Услуги,Обучение,Подписка,Прочее'),
('Active Matter', 'Аккаунты,Ключи,Услуги,Twitch Drops,Прочее');

CREATE INDEX IF NOT EXISTS idx_products_game ON products(game);
CREATE INDEX IF NOT EXISTS idx_products_category ON products(category);
CREATE INDEX IF NOT EXISTS idx_products_created ON products(created_at);

.print "База данных успешно создана!"
EOF

    # Настраиваем права доступа к базе данных
    chown -R www-data:www-data "$INSTALL_PATH/data"
    chmod 755 "$INSTALL_PATH/data"
    chmod 644 "$DB_PATH"
}

# Создание API сервера на Python
create_api_server() {
    print_info "Создание API сервера..."
    
    cat > "$INSTALL_PATH/api/app.py" << 'EOF'
from flask import Flask, request, jsonify, g
from flask_cors import CORS
import sqlite3
import os
from datetime import datetime

app = Flask(__name__)
CORS(app)

# Путь к базе данных
DATABASE = '/var/www/funpay/data/funpay.db'

def get_db():
    db = getattr(g, '_database', None)
    if db is None:
        db = g._database = sqlite3.connect(DATABASE)
        db.row_factory = sqlite3.Row
    return db

@app.teardown_appcontext
def close_connection(exception):
    db = getattr(g, '_database', None)
    if db is not None:
        db.close()

@app.route('/api/products', methods=['GET'])
def get_products():
    db = get_db()
    cursor = db.cursor()
    
    game = request.args.get('game')
    category = request.args.get('category')
    
    query = "SELECT * FROM products"
    params = []
    
    if game:
        query += " WHERE game = ?"
        params.append(game)
        if category:
            query += " AND category = ?"
            params.append(category)
    elif category:
        query += " WHERE category = ?"
        params.append(category)
    
    query += " ORDER BY created_at DESC"
    
    cursor.execute(query, params)
    products = cursor.fetchall()
    
    return jsonify([dict(product) for product in products])

@app.route('/api/products', methods=['POST'])
def add_product():
    data = request.json
    db = get_db()
    cursor = db.cursor()
    
    cursor.execute('''
        INSERT INTO products (game, category, name, description_ru, description_en, price)
        VALUES (?, ?, ?, ?, ?, ?)
    ''', (data['game'], data['category'], data['name'], 
          data['description_ru'], data['description_en'], data['price']))
    
    db.commit()
    return jsonify({'id': cursor.lastrowid, 'message': 'Product added successfully'})

@app.route('/api/products/<int:product_id>', methods=['PUT'])
def update_product(product_id):
    data = request.json
    db = get_db()
    cursor = db.cursor()
    
    cursor.execute('''
        UPDATE products 
        SET game = ?, category = ?, name = ?, description_ru = ?, description_en = ?, price = ?, updated_at = CURRENT_TIMESTAMP
        WHERE id = ?
    ''', (data['game'], data['category'], data['name'], 
          data['description_ru'], data['description_en'], data['price'], product_id))
    
    db.commit()
    return jsonify({'message': 'Product updated successfully'})

@app.route('/api/products/<int:product_id>', methods=['DELETE'])
def delete_product(product_id):
    db = get_db()
    cursor = db.cursor()
    
    cursor.execute('DELETE FROM products WHERE id = ?', (product_id,))
    db.commit()
    return jsonify({'message': 'Product deleted successfully'})

@app.route('/api/games', methods=['GET'])
def get_games():
    db = get_db()
    cursor = db.cursor()
    
    cursor.execute('SELECT name, categories FROM games ORDER BY name')
    games = cursor.fetchall()
    
    games_dict = {}
    for game in games:
        games_dict[game['name']] = game['categories'].split(',')
    
    return jsonify(games_dict)

@app.route('/api/stats', methods=['GET'])
def get_stats():
    db = get_db()
    cursor = db.cursor()
    
    # Общая статистика
    cursor.execute('SELECT COUNT(*) as total_products FROM products')
    total_products = cursor.fetchone()['total_products']
    
    cursor.execute('SELECT COUNT(DISTINCT game) as total_games FROM products')
    total_games = cursor.fetchone()['total_games']
    
    cursor.execute('SELECT COUNT(DISTINCT category) as total_categories FROM products')
    total_categories = cursor.fetchone()['total_categories']
    
    # Статистика по играм
    cursor.execute('''
        SELECT game, COUNT(*) as count 
        FROM products 
        GROUP BY game 
        ORDER BY count DESC 
        LIMIT 10
    ''')
    top_games = cursor.fetchall()
    
    return jsonify({
        'total_products': total_products,
        'total_games': total_games,
        'total_categories': total_categories,
        'top_games': [dict(game) for game in top_games]
    })

if __name__ == '__main__':
    app.run(host='127.0.0.1', port=5000, debug=False)
EOF

    # Создание службы для API сервера
    cat > "/etc/systemd/system/funpay-api.service" << EOF
[Unit]
Description=FunPay API Server
After=network.target

[Service]
Type=simple
User=www-data
Group=www-data
WorkingDirectory=$INSTALL_PATH/api
ExecStart=/usr/bin/python3 app.py
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF

    # Настройка прав доступа
    chown -R www-data:www-data "$INSTALL_PATH/api"
    chmod +x "$INSTALL_PATH/api/app.py"
    
    # Запуск службы API
    systemctl daemon-reload
    systemctl enable funpay-api.service
    systemctl start funpay-api.service
}

# Создание HTML-файла с поддержкой базы данных
create_html_file() {
    print_info "Создание HTML-файла сайта с поддержкой БД..."
    
    if [[ -n "$GITHUB_HTML_URL" ]]; then
        print_info "Скачивание HTML файла с GitHub..."
        if curl -f -L "$GITHUB_HTML_URL" -o "$INSTALL_PATH/index.html"; then
            print_info "HTML файл успешно скачан с GitHub"
            return
        else
            print_warn "Не удалось скачать HTML с GitHub, используется встроенная версия"
        fi
    fi
    
    # Встроенная версия HTML с поддержкой базы данных
    cat > "$INSTALL_PATH/index.html" << 'EOF'
<!DOCTYPE html>
<html lang="ru">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>Каталог товаров FunPay</title>
    <style>
        :root {
            --bg-primary: #121212;
            --bg-secondary: #1e1e1e;
            --bg-tertiary: #2d2d2d;
            --text-primary: #e0e0e0;
            --text-secondary: #a0a0a0;
            --accent-color: #bb86fc;
            --accent-secondary: #03dac6;
            --border-color: #333333;
            --shadow: 0 4px 12px rgba(0,0,0,0.5);
        }
        
        * {
            margin: 0;
            padding: 0;
            box-sizing: border-box;
            font-family: 'Segoe UI', Tahoma, Geneva, Verdana, sans-serif;
        }
        
        body {
            background-color: var(--bg-primary);
            color: var(--text-primary);
            line-height: 1.6;
        }
        
        .container {
            max-width: 1400px;
            margin: 0 auto;
            padding: 20px;
        }
        
        header {
            background-color: var(--bg-secondary);
            padding: 20px 0;
            box-shadow: var(--shadow);
            margin-bottom: 30px;
            border-bottom: 1px solid var(--border-color);
        }
        
        header h1 {
            text-align: center;
            font-size: 2.2rem;
            margin-bottom: 10px;
            color: var(--accent-color);
        }
        
        .main-content {
            display: grid;
            grid-template-columns: 1fr;
            gap: 20px;
            padding: 20px;
        }
        
        .info-box {
            background-color: var(--bg-secondary);
            border-radius: 10px;
            padding: 30px;
            text-align: center;
            border: 1px solid var(--border-color);
        }
        
        .info-box h2 {
            color: var(--accent-color);
            margin-bottom: 15px;
        }
        
        .stats-grid {
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
            gap: 20px;
            margin: 20px 0;
        }
        
        .stat-card {
            background-color: var(--bg-tertiary);
            padding: 20px;
            border-radius: 8px;
            text-align: center;
            border: 1px solid var(--border-color);
        }
        
        .stat-number {
            font-size: 2rem;
            font-weight: bold;
            color: var(--accent-color);
            margin-bottom: 10px;
        }
        
        .btn {
            background-color: var(--accent-color);
            color: var(--bg-primary);
            border: none;
            padding: 12px 25px;
            border-radius: 4px;
            cursor: pointer;
            font-size: 1rem;
            font-weight: 600;
            text-decoration: none;
            display: inline-block;
            margin: 10px;
            transition: background-color 0.3s;
        }
        
        .btn:hover {
            background-color: #9a67ea;
        }
        
        .btn-secondary {
            background-color: var(--bg-tertiary);
            color: var(--text-primary);
            border: 1px solid var(--border-color);
        }
        
        .btn-secondary:hover {
            background-color: var(--border-color);
        }
        
        .db-info {
            background-color: var(--bg-tertiary);
            padding: 15px;
            border-radius: 8px;
            margin: 20px 0;
            border-left: 4px solid var(--accent-secondary);
        }
    </style>
</head>
<body>
    <header>
        <div class="container">
            <h1>Каталог товаров FunPay</h1>
        </div>
    </header>
    
    <div class="container">
        <div class="main-content">
            <div class="info-box">
                <h2>Установка завершена успешно!</h2>
                <p>Сайт каталога товаров FunPay был успешно установлен на ваш сервер.</p>
                <p>Домен: <strong>YOUR_DOMAIN</strong></p>
                
                <div class="db-info">
                    <h3>📊 База данных настроена</h3>
                    <p>SQLite база данных создана и готова к использованию.</p>
                    <p><strong>Путь к БД:</strong> /var/www/funpay/data/funpay.db</p>
                </div>

                <div class="stats-grid" id="statsContainer">
                    <div class="stat-card">
                        <div class="stat-number" id="totalProducts">0</div>
                        <div>Всего товаров</div>
                    </div>
                    <div class="stat-card">
                        <div class="stat-number" id="totalGames">0</div>
                        <div>Игр в базе</div>
                    </div>
                    <div class="stat-card">
                        <div class="stat-number" id="totalCategories">0</div>
                        <div>Категорий</div>
                    </div>
                </div>

                <div style="margin-top: 30px;">
                    <a href="https://github.com/yourusername/funpay" class="btn">GitHub Репозиторий</a>
                    <a href="/api/stats" class="btn btn-secondary" target="_blank">API Статистики</a>
                    <button onclick="loadStats()" class="btn btn-secondary">Обновить статистику</button>
                </div>
            </div>
        </div>
    </div>

    <script>
        // Заменяем домен в тексте
        document.addEventListener('DOMContentLoaded', function() {
            const domainElements = document.querySelectorAll('strong');
            domainElements.forEach(el => {
                if (el.textContent === 'YOUR_DOMAIN') {
                    el.textContent = window.location.hostname;
                }
            });
            
            // Загружаем статистику при загрузке страницы
            loadStats();
        });

        // Функция загрузки статистики
        async function loadStats() {
            try {
                const response = await fetch('/api/stats');
                const stats = await response.json();
                
                document.getElementById('totalProducts').textContent = stats.total_products;
                document.getElementById('totalGames').textContent = stats.total_games;
                document.getElementById('totalCategories').textContent = stats.total_categories;
            } catch (error) {
                console.error('Ошибка загрузки статистики:', error);
                document.getElementById('statsContainer').innerHTML = 
                    '<p style="color: var(--accent-secondary);">API сервер не доступен. Проверьте, запущена ли служба funpay-api</p>';
            }
        }
    </script>
</body>
</html>
EOF

    # Заменяем YOUR_DOMAIN на реальный домен
    sed -i "s/YOUR_DOMAIN/$DOMAIN/g" "$INSTALL_PATH/index.html"
}

# Настройка прав доступа
setup_permissions() {
    print_info "Настройка прав доступа..."
    chown -R www-data:www-data "$INSTALL_PATH"
    chmod -R 755 "$INSTALL_PATH"
    chmod 644 "$INSTALL_PATH/data/funpay.db"
}

# Настройка Nginx с поддержкой API
setup_nginx() {
    print_info "Настройка Nginx с поддержкой API..."
    
    # Создание конфигурации Nginx
    cat > "/etc/nginx/sites-available/funpay" << EOF
server {
    listen 80;
    server_name $DOMAIN;
    root $INSTALL_PATH;
    index index.html;

    location / {
        try_files \$uri \$uri/ =404;
    }

    # Проксирование API запросов
    location /api/ {
        proxy_pass http://127.0.0.1:5000;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
    }

    # Для правильной работы с JavaScript и localStorage
    location ~* \.(html|js|css)$ {
        add_header Cache-Control "no-cache, no-store, must-revalidate";
        add_header Pragma "no-cache";
        add_header Expires "0";
    }

    # Безопасные заголовки
    add_header X-Frame-Options "SAMEORIGIN" always;
    add_header X-XSS-Protection "1; mode=block" always;
    add_header X-Content-Type-Options "nosniff" always;
}
EOF

    # Активация сайта
    ln -sf "/etc/nginx/sites-available/funpay" "/etc/nginx/sites-enabled/"
    
    # Отключаем дефолтный сайт
    rm -f "/etc/nginx/sites-enabled/default"
    
    # Проверка конфигурации
    if nginx -t; then
        print_info "Конфигурация Nginx проверена успешно"
    else
        print_error "Ошибка в конфигурации Nginx"
        exit 1
    fi
    
    # Перезагрузка Nginx
    systemctl reload nginx
    print_info "Nginx перезагружен"
}

# Настройка SSL с Certbot
setup_ssl() {
    print_info "Настройка SSL сертификата..."
    
    if certbot --nginx -d "$DOMAIN" --email "$EMAIL" --agree-tos --non-interactive; then
        print_info "SSL сертификат успешно установлен"
    else
        print_warn "Не удалось установить SSL сертификат. Продолжаем без HTTPS"
    fi
}

# Настройка firewall
setup_firewall() {
    print_info "Настройка firewall..."
    
    if command -v ufw >/dev/null 2>&1; then
        ufw allow 'Nginx Full'
        ufw allow 'OpenSSH'
        print_info "Firewall настроен"
    else
        print_warn "UFW не установлен, пропускаем настройку firewall"
    fi
}

# Создание службы для автозапуска
create_service() {
    print_info "Создание systemd службы..."
    
    cat > "/etc/systemd/system/funpay.service" << EOF
[Unit]
Description=FunPay Product Catalog Service
After=network.target nginx.service funpay-api.service

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/bin/true
WorkingDirectory=$INSTALL_PATH

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload
    systemctl enable funpay.service funpay-api.service
    print_info "Systemd службы созданы и активированы"
}

# Создание скрипта резервного копирования БД
create_backup_script() {
    print_info "Создание скрипта резервного копирования..."
    
    cat > "/usr/local/bin/backup_funpay_db.sh" << 'EOF'
#!/bin/bash
BACKUP_DIR="/var/backups/funpay"
DATE=$(date +%Y%m%d_%H%M%S)
DB_PATH="/var/www/funpay/data/funpay.db"

mkdir -p $BACKUP_DIR

# Создаем backup базы данных
sqlite3 $DB_PATH ".backup $BACKUP_DIR/funpay_$DATE.db"

# Архивируем backup
gzip $BACKUP_DIR/funpay_$DATE.db

# Удаляем старые backup'ы (храним только последние 30)
ls -t $BACKUP_DIR/funpay_*.db.gz | tail -n +31 | xargs -r rm

echo "Backup created: $BACKUP_DIR/funpay_$DATE.db.gz"
EOF

    chmod +x /usr/local/bin/backup_funpay_db.sh
    
    # Добавляем в cron ежедневное резервное копирование
    (crontab -l 2>/dev/null; echo "0 2 * * * /usr/local/bin/backup_funpay_db.sh") | crontab -
    
    print_info "Скрипт резервного копирования создан и добавлен в cron"
}

# Завершение установки
finish_installation() {
    print_info "=== Установка завершена ==="
    echo ""
    print_info "Доступ к сайту:"
    print_info "  HTTP: http://$DOMAIN"
    print_info "  HTTPS: https://$DOMAIN"
    echo ""
    print_info "API Endpoints:"
    print_info "  Статистика: https://$DOMAIN/api/stats"
    print_info "  Список игр: https://$DOMAIN/api/games"
    print_info "  Товары: https://$DOMAIN/api/products"
    echo ""
    print_info "База данных:"
    print_info "  Путь: $DB_PATH"
    print_info "  Резервные копии: /var/backups/funpay/"
    echo ""
    print_info "Полезные команды:"
    print_info "  Просмотр логов API: journalctl -u funpay-api -f"
    print_info "  Перезагрузка API: systemctl restart funpay-api"
    print_info "  Ручной backup БД: /usr/local/bin/backup_funpay_db.sh"
    print_info "  Обновление SSL: certbot renew"
    echo ""
    print_info "Не забудьте настроить DNS запись для домена $DOMAIN на IP этого сервера!"
}

# Основная функция
main() {
    print_info "=== Установщик FunPay с базой данных ==="
    
    check_root
    check_os
    get_parameters "$1"
    update_system
    install_dependencies
    create_directories
    create_database
    create_api_server
    create_html_file
    setup_permissions
    setup_nginx
    setup_firewall
    setup_ssl
    create_service
    create_backup_script
    finish_installation
}

# Запуск основной функции
main "$@"
