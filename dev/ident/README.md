# DieCloud · первый запуск

Мастер: `resources/first-launch.mp4`, 5,4 с, 1280 × 720, 30 кадров/с, H.264 + AAC stereo. Файл поставляется внутри приложения для macOS и Windows. Загрузка из сети и внешние шрифты или аудиосэмплы не нужны.

## Как воспроизвести сборку

Из корня проекта в среде разработки Linux с Python, NumPy, Pillow, SciPy, fontTools/Brotli, g++ с OpenMP и FFmpeg/ffprobe:

```sh
mkdir -p build/ident
python3 dev/ident/render-picture.py --proof build/ident/proof.png
python3 dev/ident/render-picture.py build/ident/picture.mp4
python3 dev/ident/render-sfx.py build/ident/effects.wav
python3 dev/ident/mux-film.py build/ident/picture.mp4 build/ident/effects.wav resources/first-launch.mp4
```

Отражения рассчитываются на трёхмерном объёме. Карта материала повторяет оригинал `resources/DieCloudeIcon.png`; профиль рельефа повторяет его буквы и маленькое облако. Рендерер строит сцену только при производстве ролика, а не при работе приложения. Звуковые эффекты синтезируются из шумов, коротких импульсов и затухающих резонансов. Музыкальных записей в ролике нет.
