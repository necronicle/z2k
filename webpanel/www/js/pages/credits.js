import { apiGet, apiGetText, apiPost, apiPostText, errHtml, errMsg, toastErr } from "../core/api.js";
import { $app, _icons, escapeHtml, skeletonBlocks } from "../core/dom.js";
import { _newLoad, _stale } from "../core/loadorder.js";
import { toast } from "../core/toast.js";
import { _updateGlobalUILock } from "../job.js";
import { strategiesShell } from "./strategies.js";

export function renderCredits() {
  $app.innerHTML = `
    <h1 class="page-title">Благодарности</h1>
    <p class="credits-intro">
      Проект живёт благодаря людям, которые вкладывают в него время и ресурсы.<br>
      <a href="https://github.com/necronicle/z2k#поддержать-проект" target="_blank" rel="noopener noreferrer">Поддержать проект</a>
    </p>

    <div class="credits-grid">
      <div class="card credits-card tester-card">
        <div class="credits-badge tester-badge">${_icons.star} Главный тестировщик</div>
        <div class="credits-name">AusterusJ</div>
        <p class="desc">
          Бесконечные часы живых тестов на роутерах, отлов регрессий ещё
          до релиза и терпение, с которым он проверяет каждую
          экспериментальную стратегию. Без него z2k был бы сильно менее
          стабильным.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">SupWgeneral</div>
        <p class="desc">
          Материальная поддержка, благодаря которой у z2k есть выделенный
          VPS под Telegram-туннель и возможность развиваться дальше.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Alexey</div>
        <p class="desc">
          За каждым стабильным релизом стоит не только код — стоят и
          спонсоры вроде Alexey, которые держат проект на плаву между
          апдейтами.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Jet_sk_ya</div>
        <p class="desc">
          Без таких людей z2k оставался бы pet-проектом одного-двух
          разработчиков. Спасибо, что вкладываешь в инструмент, которым
          пользуются сотни.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Suharik39</div>
        <p class="desc">
          Без таких сторонников z2k быстро остался бы без независимого
          источника финансирования. Спасибо за вклад в свободу
          пользователей.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">ZyaK&lt;-</div>
        <p class="desc">
          За весомый вклад в развитие проекта и веру в свободный интернет.
          Спасибо, что держишь Z2K на плаву!
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Алексей Стрельцов</div>
        <p class="desc">
          Поддержка, которая приходит тихо и по делу: благодаря таким, как
          Алексей, туннель остаётся бесплатным для всех, а проект —
          независимым от рекламы и площадок. Спасибо за веру в свободный
          интернет.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Diman86RUS</div>
        <p class="desc">
          Новый спонсор проекта. Благодаря таким людям, как Diman86RUS, z2k
          продолжает развиваться, а Telegram-туннель остаётся бесплатным для
          всех. Спасибо, что вкладываешься в свободный интернет!
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Alex</div>
        <p class="desc">
          Счета за VPS приходят каждый месяц — независимо от того, помнит
          о них кто-нибудь или нет. В этот раз их закрыл ты, и Telegram-туннель
          продолжил работать для всех, кто о существовании этих счетов даже
          не догадывается. Спасибо.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">GRM</div>
        <p class="desc">
          Спасибо, что не прошёл мимо. Сам обход работает на роутере, а всё
          вокруг него — Telegram-туннель, зеркала для обновлений, служебные
          сервисы — живёт на сервере, и за него приходят счета. Проект
          складывается из вложенного в него времени и из таких вот взносов:
          ты закрыл ту часть, которую временем не закроешь.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Dez</div>
        <p class="desc">
          Спасибо, Dez. Поддержать проект никто не обязан, и каждый раз, когда
          это всё же происходит, работать дальше становится легче.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">hoaxx</div>
        <p class="desc">
          Спасибо, hoaxx. Такая поддержка делает проект устойчивее, а работу
          над ним — спокойнее.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Mansurchick</div>
        <p class="desc">
          Спасибо, Mansurchick. Часть обхода живёт не на роутере: чтобы найти
          рабочий адрес заблокированного сайта, нужен взгляд из-за границы —
          и сервер, который этим занят, держится в том числе на таких взносах.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Dkarloff - SEO отец</div>
        <p class="desc">
          Спасибо за поддержку проекта. Такие взносы держат на плаву всё, что
          вокруг обхода — туннель, зеркала обновлений и служебные сервисы, —
          и позволяют развивать z2k дальше.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">KIBERPANK</div>
        <p class="desc">
          Спасибо, KIBERPANK. У проекта нет ни рекламы, ни платных версий —
          он держится ровно на таких людях, и благодаря им остаётся
          бесплатным для всех остальных.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">olmer2002</div>
        <p class="desc">
          Спасибо, olmer2002. Обход блокировок — не готовая вещь, а работа,
          которая не кончается: то, что открывалось вчера, завтра приходится
          открывать заново. Поддержка вроде этой покупает не отдельную
          функцию, а саму возможность продолжать — для всех, кто этим
          пользуется.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">TiaMax</div>
        <p class="desc">
          Спасибо, TiaMax. Проект живёт не разовым усилием, а тем, что кто-то
          готов поддержать его в тот момент, когда всё уже вроде бы работает
          и незаметно. Именно на такой поддержке держится то, чем каждый день
          пользуются молча.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Denis</div>
        <p class="desc">
          Спасибо, Denis. Обход блокировок — это гонка, в которой финиша нет:
          каждую неделю что-то ломают, и каждую неделю это надо чинить. Такая
          поддержка — это не «спасибо за вчера», а возможность быть готовыми
          к завтра.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Mega Man</div>
        <p class="desc">
          Спасибо, Mega Man. Проект не продаёт подписок и не показывает
          рекламу — он существует ровно настолько, насколько его готовы
          поддерживать те, кому он нужен. Каждая такая поддержка — ещё немного
          времени, которое можно потратить на то, чтобы всё просто работало.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">TheGreatYogo</div>
        <p class="desc">
          Спасибо, TheGreatYogo. Он сам айтишник, и это меняет смысл поддержки.
          Ему не надо объяснять, почему «вчера работало, сегодня нет» — это два
          разных бага, и сколько уходит не на код, а на то, чтобы понять, что
          именно поменяли на той стороне. Поддержка от человека, который мог бы
          разобрать это по строчкам и написать своё, — самая точная рецензия,
          какую тут можно получить.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">logistik77</div>
        <p class="desc">
          Спасибо, logistik77. У поддержки тут есть вполне вещественная сторона:
          сервер, через который сверяются адреса, роутеры, на которых всё ломают
          раньше, чем это доедет до людей, домены и сборки под каждую железку.
          Без этого остался бы набор скриптов, работающих у одного человека
          дома, — а не то, что можно поставить и забыть.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">b11d11</div>
        <p class="desc">
          Спасибо, b11d11. Обход живёт не на энтузиазме, а на счетах: аренда
          узла, домены, железки, на которых всё это проверяется до того, как
          попадёт к людям. Поддержка закрывает ровно эту часть — ту, которую
          из окна панели не видно, но без которой окна бы не было.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">BloodKnife39</div>
        <p class="desc">
          Спасибо, BloodKnife39. Поддержка оплачивает не только счета, но и время
          на скучную половину работы: замерить вместо того, чтобы догадаться, и
          перепроверить на живом железе до того, как выпуск уедет к людям. Эта
          половина из окна панели не видна — она заметна только тогда, когда её
          пропустили.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">SIGogelon</div>
        <p class="desc">
          Спасибо, SIGogelon. z2k ставят на роутер и забывают — и это лучшая
          оценка, какую он может получить. Чтобы так и оставалось, кто-то должен
          помнить за всех: следить за блокировками, чинить и выпускать
          обновления. Поддержка помогает делать это без перерывов.
        </p>
      </div>

      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">yozh</div>
        <p class="desc">
          Спасибо, yozh. Блокировки меняются быстрее, чем выходят релизы, и
          догонять их приходится постоянно: проверять, что перестало работать,
          искать, чем это обойти, и доводить найденное до роутеров. Поддержка
          оплачивает именно эту гонку.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Altaec</div>
        <p class="desc">
          Спасибо, Altaec, за поддержку z2k. Она помогает оплачивать серверы,
          проверять изменения на роутерах и выпускать обновления для всех,
          кто пользуется проектом.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">DIDIQ Rawa</div>
        <p class="desc">
          Спасибо, DIDIQ Rawa, за поддержку z2k. Благодаря тебе мы можем
          проверять изменения на живых сетях и быстрее доставлять исправления
          тем, кто пользуется проектом каждый день.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">GregMSK</div>
        <p class="desc">
          Спасибо, GregMSK, за поддержку z2k. На такие взносы живут сервер
          Telegram-туннеля и зеркала обновлений, которыми пользуются все.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Кожевников</div>
        <p class="desc">
          Спасибо, Кожевников. Кожевник неделями вымачивает, мнёт и дубит
          сырую шкуру, чтобы потом ремень годами носили, не вспоминая о нём.
          С обходом то же самое: ночные замеры, сотни проверок и откатов —
          ради того, чтобы у человека просто открылся сайт. Спасибо, что
          вложился в эту выделку.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">bootnet</div>
        <p class="desc">
          Спасибо, bootnet. Всё начинается с загрузки и держится на сети, и в
          твоём имени есть и то и другое. Такая поддержка оплачивает узел,
          зеркала обновлений и проверку на живом железе, то есть то, что
          работает у всех незаметно.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">ewgen911</div>
        <p class="desc">
          Спасибо, ewgen911. Номер 911 набирают, когда помощь нужна прямо
          сейчас, и с обходом так же: сайт перестал открываться — чинить надо
          сегодня, а не к следующему релизу. Поддержка оплачивает узел, зеркала
          обновлений и проверки на живых роутерах, без которых такой скорости
          не бывает.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">cmfifty</div>
        <p class="desc">
          Спасибо, cmfifty. Пятьдесят сантиметров — это ровно тот шаг, на
          который блокировки каждый раз уходят вперёд, и его приходится
          догонять: замер, правка, проверка, релиз. Поддержка оплачивает узел,
          зеркала и проверки на живом железе, то есть каждый такой шаг.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Ret80</div>
        <p class="desc">
          Спасибо, Ret80. Восьмидесятый порт — это голый HTTP, с которого всё
          начиналось: там цензору видно каждое слово, и первые обходы учились
          именно на нём. Сейчас трафик ушёл на 443 и в QUIC, а работа осталась
          та же: замер, правка, проверка, релиз. Поддержка оплачивает узел,
          зеркала обновлений и проверки на живых роутерах.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Шулепов Александр</div>
        <p class="desc">
          Спасибо, Александр. Когда прежний адрес сервера перестаёт открываться
          из части сетей, переезжать приходится за одну ночь: поднять новый вход
          рядом со старым, проверить его из затронутых сетей, выпустить
          обновление и не оборвать соединения тем, у кого всё ещё работает.
          Поддержка оплачивает именно такие экстренные переезды: запасные
          адреса, время на перенос и проверки на живых роутерах.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Андрюшка</div>
        <p class="desc">
          Есть люди, благодаря которым у проекта горит свет, у серверов оплачена
          аренда, а у разработчика есть повод улыбнуться посреди ночной отладки.
          Андрюшка — один из них. Спасибо за поддержку: она превращается в
          работающие серверы, доступные обновления и время, чтобы довести
          очередное «почти работает» до «работает».
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Marshmalick</div>
        <p class="desc">
          Спасибо, Marshmalick. В мире, где на каждый свободный проход спешат
          залить бетон, особенно приятно получить от кого-то маршмеллоу для
          ночного костра. Сидим, греемся о роутер, чертим на салфетке очередной
          обход. Твоя поддержка даёт этой экспедиции ещё одну ночь: сервер
          оплачен, чай не остыл, а в стене уже подозрительно сквозит.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Mustang</div>
        <p class="desc">
          Спасибо, Mustang. Мустанги когда-то ушли из загонов и обратно не
          просятся, так что обходить заборы у них в крови. У нас работа та же:
          появился новый забор, замерили, нашли проход, выпустили обновление.
          Твоя поддержка оплачивает сервер, зеркала и проверки на живых
          роутерах, и табун идёт дальше.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Роман Борисович</div>
        <p class="desc">
          Спасибо, Роман Борисович. В хорошем романе герой находит выход, даже
          если автор уже замуровал дверь и потерял ключ от запасной. У нас сюжет
          похожий: блокировки меняются, мы замеряем, что случилось, находим
          проход и выпускаем обновление, чтобы домашний роутер не застрял на
          самой интересной главе. Поддержка оплачивает сервер, зеркала
          обновлений и проверки на живых роутерах.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">zelenewruan</div>
        <p class="desc">
          Спасибо, zelenewruan. В твоём нике нашёлся целый запас зелени, а у
          z2k как раз есть привычка расти там, где условия для этого никто
          не согласовывал. Ты подкинул этому упрямому ростку сил, хотя
          инструкция «просто добавь воды» с роутерами почему-то не работает.
          Твой вклад помогает содержать серверы, готовить новые версии и
          возиться с настоящими Keenetic, пока очередная идея проходит
          проверку делом.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Den</div>
        <p class="desc">
          Den, спасибо тебе за поддержку z2k. Ты помогаешь оплачивать серверы и
          зеркала обновлений, готовить новые версии и проверять их на настоящих
          роутерах Keenetic. За каждой версией стоит работа, и твой вклад
          помогает её продолжать. Спасибо, что поддерживаешь проект — для нас
          это много значит.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">WanTBeeR</div>
        <p class="desc">
          WanTBeeR оплачивает токены ИИ, которые мы тратим на разработку z2k.
          С ними разбираем логи, ищем причины сбоев и проверяем правки.
          WanTBeeR, спасибо за токены! Они уходят в дело.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Kurdt_Kobain</div>
        <p class="desc">
          Kurdt_Kobain, спасибо за поддержку z2k! Первый рифф Smells Like Teen Spirit
          узнаёшь за секунду. Хочется, чтобы и ролик с ним запускался так же быстро.
          Твой вклад помогает нам проверять обновления на настоящих Keenetic и
          разбираться, почему вместо любимого концерта на экране крутится кружок.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Сергей</div>
        <p class="desc">
          Спасибо, Сергей. Когда в чате пишут «на компьютере работает, а на
          телевизоре нет», начинается самое интересное. Нужно поймать сбой на
          настоящем Keenetic, разобраться, где застревает соединение, и проверить
          правку перед выпуском. Твоя поддержка помогает доводить такие истории
          до сообщения «проверил, теперь работает».
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">За нашу Советскую Родину</div>
        <p class="desc">
          Товарищ, твою радиограмму получили. Точки, тире и перевод на серверы —
          всё дошло! Спасибо от команды z2k и от тех, чьё «мам, я дома» сегодня
          пролетит через туннель.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">здесь был Серж</div>
        <p class="desc">
          Серж, спасибо за донат! Надпись оставляем тут. Даже если сбросить роутер
          до заводских и поставить z2k заново, всё равно будет видно, кто здесь был.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Jora</div>
        <p class="desc">
          Jora, спасибо за донат! Когда всё заработало на первом роутере, мы
          достаём второй. Твоя поддержка помогает нам ловить сюрпризы до релиза.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Bart555</div>
        <p class="desc">
          Bart555, на школьной доске в Спрингфилде кто-то 555 раз написал мелом
          «Я больше не буду перезагружать роутер на самом интересном месте».
          Почерк знакомый. Спасибо за донат!
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">RuGvid</div>
        <p class="desc">
          RuGvid — за тихое волшебство, которое дома замечают по одной фразе:
          «Да всё грузится, а что?» Спасибо, что помогаешь нам слышать её почаще.
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Добродеятель</div>
        <p class="desc">
          Редкий случай, когда никнейм можно смело использовать вместо описания заслуг.
          Масштаб добрых дел скромно оставим за кадром, но скажем честно — благодаря
          тебе у z2k стало гораздо больше возможностей. Спасибо за невероятную щедрость!
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Werter1</div>
        <p class="desc">
          Пока мы искали рабочие стратегии обхода блокировок, Werter1 нашёл рабочую
          стратегию поддержки разработчиков. И надо признать, эффективность у неё
          впечатляющая. Огромное спасибо за весомый вклад в будущее z2k!
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Джин Тоник</div>
        <p class="desc">
          У z2k свой рецепт. Одна часть кода, две части ночных тестов,
          лёд по вкусу. Взболтать, перемешать. Роутер не трогать,
          он наконец заработал. Джин Тоник, спасибо за поддержку!
          Первый тост — за тебя!
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Phenomenon</div>
        <p class="desc">
          Провайдер пишет «Доступ ограничен», а YouTube на телевизоре
          спрашивает «Вы всё ещё смотрите?» Смотрим, родной, смотрим.
          Учёные называют это феноменом, а мы даже знаем его ник.
          Phenomenon, спасибо за поддержку z2k! ❤️
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Татарин</div>
        <p class="desc">
          Звонок в дверь. «Кто там?» — «От Татарина». Пока мы шли открывать,
          роутер уже открыл YouTube, Instagram и ещё пол-интернета.
          Татарин, спасибо за поддержку z2k! ❤️
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Евгений</div>
        <p class="desc">
          Ключ подошёл, мебель та же. А когда телефон сам подключился к Wi-Fi,
          у Жени Лукашина уже не осталось сомнений, что он дома.
          Евгений, с лёгким паром и спасибо за поддержку z2k! ❤️
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">pro100AP</div>
        <p class="desc">
          — А сложно было сделать, чтобы всё включалось одной кнопкой?<br>
          — Кнопку за пять минут нарисовали. С остальным до сих пор возимся.<br><br>
          pro100AP, спасибо, что помогаешь нам делать всё про100! ❤️
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">@Evgennijjj</div>
        <p class="desc">
          — А почему тут три j подряд? Пакеты дублируются?<br>
          — Руки убери, это ник спонсора!<br><br>
          @Evgennijjj, докладываем, все три на месте. Спасибо за поддержку z2k! ❤️
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">ShielD</div>
        <p class="desc">
          — Щит взяли?<br>
          — Взяли.<br>
          — А стену чем пробивать будем?<br>
          — Ты первый день в z2k? Мы её обойдём!<br><br>
          ShielD, спасибо, что прикрываешь нас! ❤️
        </p>
      </div>
      <div class="card credits-card sponsor-card">
        <div class="credits-badge sponsor-badge">${_icons.heart} Спонсор проекта</div>
        <div class="credits-name">Evgen LITOVCHENKO</div>
        <p class="desc">
          По протоколу TCP на полученный пакет полагается ответить ACK.
          На такие пакеты, как твой, хочется ответить ОБНЯЛ.<br><br>
          Evgen LITOVCHENKO, спасибо за поддержку z2k! ❤️
        </p>
      </div>
    </div>
  `;
}

const STRATEGY_POOL_NAMES = {
  rkn_tcp: "Заблокированные сайты (TCP)",
  yt_tcp:  "YouTube (TCP)",
  gv_tcp:  "YouTube видео (TCP)",
  quic: "QUIC (все сайты)",
  // Имя до 16.09.2026 — встречается в старых строках состояния и в сводке.
  yt_quic: "YouTube (QUIC/UDP)",
  discord_udp: "Дискорд, голос (UDP)",
};

export async function renderStrategies() {
  $app.innerHTML = strategiesShell("config", `
    <div class="card">
      <p class="desc">
        Обычно z2k подбирает стратегию сам: пробует варианты по очереди и
        закрепляет ту, что заработала. Здесь можно взять любой пул под себя и
        задать свою строку параметров — тогда для него подбор выключается и
        работает ровно то, что вы написали. Остальные пулы продолжат
        подбираться автоматически.
      </p>
      <p class="desc">
        <b>Свои строки переживают обновления и переустановку.</b> Перед
        сохранением строка проверяется движком: непрошедшая проверку не
        применяется, потому что одна ошибка в ней останавливает обход целиком,
        а не только этот пул.
      </p>
      <p class="desc">
        Нужно не на весь пул, а разово поправить один домен — это на вкладке
        <a href="#/state">«Автоподбор»</a>.
      </p>
    </div>
    <div id="strategy-pools">${skeletonBlocks(4)}</div>
  `);
  loadStrategyPools();
  _updateGlobalUILock();
}

async function loadStrategyPools() {
  const host = document.getElementById("strategy-pools");
  if (!host) return;
  const seq = _newLoad("strategyPools");
  let d;
  try {
    d = await apiGet("/strategy/pools");
  } catch (e) {
    if (_stale("strategyPools", seq)) return;
    host.innerHTML = `<p class="desc">Не удалось загрузить: ${errHtml(e)}</p>`;
    return;
  }
  if (_stale("strategyPools", seq)) return;
  const pools = (d && d.pools) || [];
  host.innerHTML = pools.map(p => {
    const custom = p.custom === 1 || p.custom === "1";
    const title = STRATEGY_POOL_NAMES[p.pool] || p.pool;
    return `
      <div class="card" data-pool="${escapeHtml(p.pool)}">
        <div class="toggle-row">
          <div class="t-text">
            <div class="t-name">${escapeHtml(title)}</div>
            <div class="t-desc">${custom
              ? "Своя стратегия — автоподбор для этого пула выключен"
              : "Автоподбор: стратегия выбирается и меняется автоматически"}</div>
          </div>
          <button type="button" class="btn ${custom ? "" : "btn-primary"}" data-act="mode">
            ${custom ? "Вернуть авто" : "Своя стратегия"}
          </button>
        </div>
        <div class="strategy-editor" hidden>
          <textarea class="strategy-text" rows="6" spellcheck="false"
            placeholder="--lua-desync=fake:dir=out:repeats=2 …"></textarea>
          <div class="btn-row" style="margin-top:10px">
            <button type="button" class="btn" data-act="check">Проверить</button>
            <button type="button" class="btn btn-primary" data-act="save">Сохранить и применить</button>
          </div>
          <p class="desc strategy-msg" hidden></p>
        </div>
      </div>`;
  }).join("");

  host.querySelectorAll("[data-pool]").forEach(card => {
    const pool = card.getAttribute("data-pool");
    const ed   = card.querySelector(".strategy-editor");
    const ta   = card.querySelector(".strategy-text");
    const msg  = card.querySelector(".strategy-msg");
    const say = (text, good) => {
      msg.hidden = false;
      msg.textContent = text;
      msg.style.color = good ? "var(--good)" : "var(--bad)";
    };

    const isCustom = card.querySelector('[data-act="mode"]').textContent.trim() === "Вернуть авто";
    if (isCustom) { ed.hidden = false; loadStrategyText(pool, ta, say); }

    card.querySelector('[data-act="mode"]').addEventListener("click", async () => {
      if (isCustom) {
        if (!confirm(`Вернуть «${STRATEGY_POOL_NAMES[pool] || pool}» на автоподбор?\n\nВаша строка будет удалена.`)) return;
        try {
          const result = await apiPost("/strategy/pool/reset", { pool });
          toast(result.restarted
            ? "Пул вернулся на автоподбор, служба перезапущена"
            : "Автоподбор восстановлен и включится при запуске службы");
        }
        catch (e) { toastErr("Ошибка: ", e); return; }
        loadStrategyPools();
      } else {
        ed.hidden = !ed.hidden;
        if (!ed.hidden && !ta.value) loadStrategyText(pool, ta, say);
      }
    });

    card.querySelector('[data-act="check"]').addEventListener("click", async () => {
      say("Проверяю…", true);
      try {
        const r = await apiPostText("/strategy/pool/validate?pool=" + encodeURIComponent(pool), ta.value);
        if (r && r.valid) {
          // Подбор по домену выдаёт ОДИН приём, а движку нужен полный набор
          // опций пула. Бекенд достраивает недостающее сам — и возвращает то,
          // что реально применится. Показываем это в том же поле: иначе
          // человек сохранит одно, а работать будет другое, и он об этом не
          // узнает.
          const done = r.line && r.line.trim() !== ta.value.trim();
          if (done) ta.value = r.line;
          say(done
            ? "Строка корректна. Дописал недостающие параметры пула — применится то, что в поле"
            : "Строка корректна — можно сохранять", true);
        }
        else say("Не принято движком: " + (r && r.error ? r.error : "неизвестная ошибка"), false);
      } catch (e) { say("Ошибка проверки: " + errMsg(e), false); }
    });

    card.querySelector('[data-act="save"]').addEventListener("click", async () => {
      // Пустое поле — это либо неудавшееся чтение, либо ничего не введено.
      // И то и другое ушло бы на бекенд пустым телом поверх рабочей строки.
      if (!ta.value.trim()) {
        say("Строка пустая — сохранять нечего. Чтобы отключить свою строку, вернитесь на автоподбор.", false);
        return;
      }
      say("Проверяю и применяю…", true);
      try {
        const result = await apiPostText("/strategy/pool/save?pool=" + encodeURIComponent(pool), ta.value);
        toast(result.restarted
          ? "Стратегия применена, служба перезапущена"
          : "Стратегия сохранена и применится при запуске службы");
      } catch (e) {
        say(errMsg(e) || "Не удалось применить стратегию", false);
        return;
      }
      loadStrategyPools();
    });
  });
}

async function loadStrategyText(pool, ta, say) {
  try {
    ta.value = await apiGetText("/strategy/pool?pool=" + encodeURIComponent(pool));
  } catch (e) {
    // Молчаливая пустая textarea читается как «строка пропала»: юзер жмёт
    // «Сохранить и применить», и на бекенд уходит пустое тело поверх
    // работающей строки. Поэтому — сказать вслух и не подсовывать пустоту.
    ta.value = "";
    if (say) say("Не удалось прочитать текущую строку: " + errMsg(e) +
                 ". Не сохраняйте, пока она не загрузится — отправится пустая.", false);
  }
}
