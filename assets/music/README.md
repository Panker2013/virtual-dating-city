# VELVET Music · Suno drop-in

Плеер VELVET сначала ищет файл `assets/music/<track-id>.mp3`.
Если файл есть — играет он (Suno). Если файла нет — играет генеративный
WebAudio-трек того же жанра, поэтому музыка работает уже сейчас и без трат.

Кредиты Suno без подтверждения Андрея не тратятся. Когда Андрей подтвердит,
генерируйте треки по промптам ниже и кладите файлы с точными именами —
код менять не нужно, плеер подхватит их сам.

Общий стиль для всех промптов: *instrumental, no vocals, dark luxury velvet
nightclub in Tel Aviv / Jaffa, champagne gold and cyan neon, elegant,
seamless loop feel, clean mix, no sudden drops*.

## Бар (bar)
- `bar-deep-velvet.mp3` — deep house, 118 BPM, warm sub bass, velvet pads, rooftop night
- `bar-neon-rooftop.mp3` — nu-disco, 112 BPM, funky bassline, neon sunset over the sea
- `bar-yaffo-nights.mp3` — oriental chill, hijaz scale, oud and soft electronic beat, old Jaffa alleys
- `bar-midnight-jazz.mp3` — lounge jazz quartet, brushed drums, double bass, midnight bar
- `bar-synth-sunset.mp3` — synthwave, analog arpeggios, sunset drive along the promenade
- `bar-bossa-marina.mp3` — bossa nova, nylon guitar, sea breeze, marina café

## Ресторан (restaurant)
- `rest-piano-tahina.mp3` — piano jazz trio, elegant dinner, stone arches
- `rest-strings-jaffa.mp3` — cinematic strings, old Jaffa, lanterns and bougainvillea
- `rest-bossa-balcon.mp3` — bossa nova terrace, olive trees, slow evening
- `rest-cafe-paris.mp3` — french café accordion and guitar, marble tables
- `rest-oud-fusion.mp3` — oud fusion with Mediterranean groove, evening market spices
- `rest-guitar-sea.mp3` — classical guitar by the sea, fountain brunch

## Салон (salon)
- `salon-velvet-waltz.mp3` — velvet waltz orchestra, Thursday prime salon, champagne
- `salon-champagne-swing.mp3` — champagne swing big band, elegant dance floor
- `salon-noir-tango.mp3` — noir tango, bandoneon and strings, dramatic romance
- `salon-slow-soul.mp3` — slow soul instrumental, warm Rhodes, intimate
- `salon-rnb-midnight.mp3` — midnight R&B instrumental, silky chords, soft beat
- `salon-ambient-luxe.mp3` — ambient luxe, glassy pads, private members club

## Город (city)
- `city-promenade.mp3` — Mediterranean pop instrumental, Tel Aviv promenade, golden hour
- `city-market-morning.mp3` — market groove, oriental percussion, morning spices and fruit
- `city-bauhaus-walk.mp3` — indie lounge, Bauhaus street, cinema evening
- `city-park-fountain.mp3` — park acoustic, fountain, ficus trees, first meeting
- `city-night-drive.mp3` — night drive electronic, Ayalon highway neon
- `city-sea-breeze.mp3` — sea chill, soft waves in the mix, slow sunset

Длительность файла может отличаться от каталожной: если файл короче,
трек честно закончится и очередь пойдёт дальше; если длиннее — плеер
остановит его в конце каталожной длительности, чтобы очередь не ломалась.
