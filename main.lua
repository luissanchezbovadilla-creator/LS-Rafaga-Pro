require "import"
import "android.provider.Settings"
import "android.widget.*"
import "com.androlua.*"
import "android.app.AlertDialog"
import "android.content.DialogInterface"
import "android.text.InputType"
import "android.view.WindowManager"
import "java.lang.Thread"
import "java.lang.Runnable"
import "android.content.Context"
import "android.text.TextWatcher"
import "luajava"
import "android.graphics.Rect"
import "android.media.ToneGenerator"
import "android.media.AudioManager"
import "android.view.accessibility.AccessibilityNodeInfo"
import "android.content.Intent"
import "android.net.Uri"
import "android.view.Gravity"
import "android.os.PowerManager"

-- ==========================================================
-- 1. UNIFICACION DE CONTEXTO Y SERVICIOS DE ENERGIA
-- ==========================================================
local context = activity or service
if not service then
  print("Este plugin requiere ejecutarse como un servicio de accesibilidad.")
  return true
end

local powerManager = context.getSystemService(Context.POWER_SERVICE)

-- ==========================================================
-- 1B. VERSION Y ACTUALIZACIONES AUTOMATICAS (GitHub)
-- ==========================================================
-- Marca interna que identifica este plugin (no borrar): LS_RAFAGA_PLUGIN
local VERSION_LOCAL = 22
local URL_VERSION = "https://raw.githubusercontent.com/luissanchezbovadilla-creator/LS-Rafaga-Pro/refs/heads/main/version.txt"
local URL_PLUGIN = "https://raw.githubusercontent.com/luissanchezbovadilla-creator/LS-Rafaga-Pro/refs/heads/main/main.lua"
-- Cada cuantos segundos se busca una actualizacion sola (6 horas)
local INTERVALO_REVISION = 6 * 3600

local prefsAutoClicker = context.getSharedPreferences("LSAccesibleClickerPrefs", Context.MODE_PRIVATE)
local rutaActualizacion = tostring(context.getFilesDir().getAbsolutePath()) .. "/ls_rafaga_actualizacion.lua"

-- Si ya hay una version mas nueva descargada, se ejecuta esa en lugar de esta.
if not _G.LSRafaga_CargandoActualizacion and prefsAutoClicker.getInt("versionActualizacion", 0) > VERSION_LOCAL then
  local fnActualizada = nil
  pcall(function() fnActualizada = loadfile(rutaActualizacion) end)
  if fnActualizada then
    _G.LSRafaga_CargandoActualizacion = true
    local okAct, resAct = pcall(fnActualizada)
    _G.LSRafaga_CargandoActualizacion = false
    if okAct then return resAct end
    -- Si la actualizacion falla, se descarta y se sigue con esta version
    pcall(function()
      prefsAutoClicker.edit().putInt("versionActualizacion", 0).apply()
    end)
  end
end

-- Muestra el numero interno como version: 20 -> 2.0, 12 -> 1.2
local function textoVersion(n)
  local v = tonumber(n) or 0
  return tostring(math.floor(v / 10)) .. "." .. tostring(math.floor(v % 10))
end

local function fechaATiempo(texto)
  local y, m, d = tostring(texto):match("(%d+)-(%d+)-(%d+)")
  if not y then return nil end
  return os.time({year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 0, min = 0, sec = 0})
end

local function resumirError(e)
  local t = tostring(e or "sin detalle")
  t = t:gsub("[\r\n]+", " ")
  if #t > 180 then t = t:sub(1, 180) end
  return t
end

-- Lee todo el contenido de un flujo de entrada (devuelve un ByteArrayOutputStream)
local function leerFlujo(entrada)
  local ClaseBytes = luajava.bindClass("java.io.ByteArrayOutputStream")
  local ClaseArreglo = luajava.bindClass("java.lang.reflect.Array")
  local tipoByte = luajava.bindClass("java.lang.Byte").TYPE
  local buffer = ClaseArreglo.newInstance(tipoByte, 8192)
  local bos = ClaseBytes()
  while true do
    local n = entrada.read(buffer)
    if n < 0 then break end
    bos.write(buffer, 0, n)
  end
  entrada.close()
  return bos
end

-- Metodo A: conexion HTTP con tiempos de espera
local function descargarMetodoA(url)
  local URL = luajava.bindClass("java.net.URL")
  local conexion = URL(url .. "?t=" .. tostring(os.time())).openConnection()
  conexion.setConnectTimeout(6000)
  conexion.setReadTimeout(10000)
  conexion.setUseCaches(false)
  local codigo = conexion.getResponseCode()
  if codigo ~= 200 then error("HTTP " .. tostring(codigo), 0) end
  return leerFlujo(conexion.getInputStream())
end

-- Metodo B: lectura directa de la direccion
local function descargarMetodoB(url)
  local URL = luajava.bindClass("java.net.URL")
  return leerFlujo(URL(url .. "?t=" .. tostring(os.time())).openStream())
end

-- Descarga una direccion. Devuelve los bytes, o nil y el motivo del fallo
local function descargarBytes(url)
  local okA, resA = pcall(descargarMetodoA, url)
  if okA and resA then return resA end
  local errA = tostring(resA)
  -- Si el servidor respondio con un error, no tiene caso reintentar
  if errA:find("HTTP", 1, true) then return nil, errA end
  local okB, resB = pcall(descargarMetodoB, url)
  if okB and resB then return resB end
  return nil, errA .. " / " .. tostring(resB)
end

-- Lee version.txt: devuelve numero de version y fecha de vencimiento.
-- Acepta mayusculas, "version: 21", "version=2.1" y archivos con codificacion rara.
-- Si falla, devuelve nil y el motivo.
local function leerVersionRemota()
  local bos, err = descargarBytes(URL_VERSION)
  if not bos then return nil, err end
  local texto = ""
  pcall(function() texto = tostring(bos.toString("UTF-8")) end)
  -- Limpieza: quitar caracteres nulos (archivos UTF-16) y pasar a minusculas
  pcall(function() texto = texto:gsub("\0", "") end)
  texto = texto:lower()

  local entero, decimal = texto:match("version[%s=:]*(%d+)[%.,]?(%d*)")
  local v = nil
  if entero then
    v = tonumber(entero)
    if decimal and decimal ~= "" then
      v = v * 10 + tonumber(decimal:sub(1, 1))
    end
  end
  local vence = texto:match("vence[%s=:]*(%d+%-%d+%-%d+)")

  if not v then
    local muestra = texto:gsub("[^%w%p ]", " "):sub(1, 40)
    return nil, "version.txt sin formato valido. Empieza con: " .. muestra
  end
  return v, vence
end

-- Descarga el plugin nuevo, lo valida y lo deja listo para la proxima vez
local function instalarActualizacion(versionRemota)
  local instalada = false
  local detalle = ""
  local ok, errPcall = pcall(function()
    local bos, errD = descargarBytes(URL_PLUGIN)
    if not bos then
      detalle = "no se pudo descargar el plugin: " .. tostring(errD)
      return
    end
    if bos.size() < 5000 then
      detalle = "el archivo del plugin descargado es demasiado pequeno"
      return
    end

    local rutaTemp = rutaActualizacion .. ".tmp"
    local ClaseSalida = luajava.bindClass("java.io.FileOutputStream")
    local fos = ClaseSalida(rutaTemp)
    bos.writeTo(fos)
    fos.close()

    -- Validacion 1: que sea codigo Lua correcto
    local fn = loadfile(rutaTemp)
    if not fn then
      detalle = "el plugin descargado tiene errores de codigo"
      return
    end

    -- Validacion 2: que sea este plugin y que su version coincida
    local f = io.open(rutaTemp, "rb")
    if not f then
      detalle = "no se pudo leer el archivo descargado"
      return
    end
    local contenido = f:read("*a")
    f:close()
    if not contenido:find("LS_RAFAGA_PLUGIN", 1, true) then
      detalle = "el archivo descargado no es este plugin"
      return
    end
    local versionArchivo = tonumber(contenido:match("local VERSION_LOCAL = (%d+)"))
    if not versionArchivo or versionArchivo < versionRemota then
      detalle = "el numero de version del plugin no coincide con version.txt"
      return
    end

    local ClaseArchivo = luajava.bindClass("java.io.File")
    local destino = ClaseArchivo(rutaActualizacion)
    if destino.exists() then destino.delete() end
    if ClaseArchivo(rutaTemp).renameTo(destino) then
      prefsAutoClicker.edit().putInt("versionActualizacion", versionArchivo).apply()
      instalada = true
    else
      detalle = "no se pudo guardar la actualizacion"
    end
  end)
  if not ok then detalle = tostring(errPcall) end
  return instalada, detalle
end

-- Busca actualizaciones y renueva la licencia.
-- Devuelve: "instalada", "actual", "sinconexion" o "error" (y un detalle)
local function revisarActualizaciones()
  local vRemota, extra = leerVersionRemota()
  if not vRemota then return "sinconexion", extra end
  local vence = extra

  if vence and fechaATiempo(vence) then
    prefsAutoClicker.edit().putString("licenciaVence", vence).apply()
  end
  prefsAutoClicker.edit().putLong("ultimaRevision", os.time()).apply()

  local vActual = math.max(VERSION_LOCAL, prefsAutoClicker.getInt("versionActualizacion", 0))
  if vRemota > vActual then
    local okInstalar, detalle = instalarActualizacion(vRemota)
    if okInstalar then return "instalada", vRemota end
    return "error", detalle
  end
  return "actual"
end

-- Ejecuta la revision en segundo plano (o esperando un poco si sincrono es true)
local function ejecutarRevision(sincrono, alTerminar)
  local resultado = nil
  local hilo = Thread(Runnable({
    run = function()
      local ok, r, v = pcall(revisarActualizaciones)
      if not ok then
        v = r
        r = "error"
      end
      resultado = r
      if alTerminar then pcall(alTerminar, r, v) end
    end
  }))
  hilo.start()
  if sincrono then pcall(function() hilo.join(7000) end) end
  return resultado
end

local function limiteLicencia()
  local guardado = tostring(prefsAutoClicker.getString("licenciaVence", ""))
  local t = nil
  if guardado ~= "" then t = fechaATiempo(guardado) end
  if t then return t end
  return os.time({year = 2027, month = 9, day = 1, hour = 0, min = 0, sec = 0})
end

-- ==========================================================
-- 2. CONSTANTES DE ARQUITECTURA
-- ==========================================================
-- Pausa entre clics en TikTok (toque por coordenadas). En Jieshuo solo
-- funciona bien entre 100 y 120 ms.
local PAUSA_TIKTOK = 120
-- Pausa entre clics en plugins y otras apps (clic por posicion)
local PAUSA_PLUGIN = 100
-- Pausa tras un clic fallido en plugins
local PAUSA_FALLO = 60
-- Reintentos por clic cuando el juego esta redibujando el boton
local REINTENTOS_POR_CLIC = 6
-- Clics fallidos seguidos para dar el boton por perdido
local FALLOS_MAXIMOS = 40
-- Espera final (ms) para que la app termine de procesar los ultimos toques
local ESPERA_FINAL = 1500

-- ==========================================================
-- 3. MOTOR DE LICENCIAMIENTO POR TIEMPO
-- ==========================================================
if os.time() >= limiteLicencia() then
  -- Antes de bloquear, se intenta renovar la licencia por internet
  ejecutarRevision(true, nil)
  if os.time() >= limiteLicencia() then
    service.speak("Licencia expirada. El periodo ha concluido. Comunicate con LS Accesible.")
    return true
  end
end

-- ==========================================================
-- 4. INTERRUPTOR DE CANCELACION GLOBAL
-- ==========================================================
if _G.LSAccesible_Rafaga_Activa then
  _G.LSAccesible_Rafaga_Activa = false
  service.speak("Rafaga cancelada.")
  return true
end

-- ==========================================================
-- 5. EXTRACCION ANTICIPADA DE COORDENADAS Y NODO (CRITICO PARA EL FOCO)
-- ==========================================================
local nodoEnfocado = service.findFocus(AccessibilityNodeInfo.FOCUS_ACCESSIBILITY)
if not nodoEnfocado then
  service.speak("Error. Enfoca primero el boton que deseas pulsar antes de ejecutar el plugin.")
  return true
end

local limites = Rect()
nodoEnfocado.getBoundsInScreen(limites)
local cordenadaX = limites.centerX()
local cordenadaY = limites.centerY()

if cordenadaX < 0 or cordenadaY < 0 then
  service.speak("Error. No se pudo obtener una coordenada valida en pantalla.")
  return true
end

local nombrePaquete = ""
if nodoEnfocado.getPackageName() then
  nombrePaquete = tostring(nodoEnfocado.getPackageName())
end

local esTikTok = (nombrePaquete == "com.zhiliaoapp.musically" or nombrePaquete == "com.ss.android.ugc.trill")

-- Busqueda automatica de actualizaciones (en segundo plano, cada 6 horas)
do
  local ultima = 0
  pcall(function() ultima = prefsAutoClicker.getLong("ultimaRevision", 0) end)
  if os.time() - ultima > INTERVALO_REVISION then
    ejecutarRevision(false, function(res, nuevaVersion)
      if res == "instalada" and not esTikTok then
        service.speak("Actualizacion instalada. Version " .. textoVersion(nuevaVersion) .. ". Se usara la proxima vez que ejecutes el plugin.")
      end
    end)
  end
end

-- ==========================================================
-- 5B. HERRAMIENTAS DE CLIC
-- ==========================================================
-- Busca el elemento pulsable: el propio nodo enfocado o uno de sus padres.
local function buscarNodoClicable(nodo)
  local actual = nodo
  local nivel = 0
  while actual and nivel < 6 do
    local esClicable = false
    pcall(function()
      esClicable = actual.isClickable() and actual.isEnabled()
    end)
    if esClicable then return actual end
    local padre = nil
    pcall(function() padre = actual.getParent() end)
    actual = padre
    nivel = nivel + 1
  end
  return nil
end

-- Clic sobre un elemento. Devuelve true si el sistema lo acepto.
local function clicSobreNodo(nodo)
  if not nodo then return false end
  local ok1, res = pcall(function()
    return nodo.performAction(AccessibilityNodeInfo.ACTION_CLICK)
  end)
  if ok1 and res then return true end
  pcall(function() nodo.refresh() end)
  local ok2, res2 = pcall(function()
    return nodo.performAction(AccessibilityNodeInfo.ACTION_CLICK)
  end)
  if ok2 and res2 then return true end
  return false
end

-- Busca, en las ventanas de la pantalla, el elemento pulsable que esta en
-- la posicion (x, y). No depende del foco ni del nombre del elemento, asi
-- que sigue funcionando aunque el juego redibuje sus botones en cada clic.
local function buscarPorPosicion(x, y)
  local rectTmp = Rect()
  local mejor = nil
  local mejorArea = nil

  local function recorrer(nodo, nivel)
    if not nodo or nivel > 14 then return end
    local okb = pcall(function() nodo.getBoundsInScreen(rectTmp) end)
    local ancho = 0
    local alto = 0
    local dentro = true
    if okb then
      ancho = rectTmp.width()
      alto = rectTmp.height()
      dentro = rectTmp.contains(x, y)
    end
    if okb and ancho > 0 and alto > 0 and not dentro then return end
    if okb and dentro then
      local clicable = false
      pcall(function() clicable = nodo.isClickable() and nodo.isEnabled() end)
      if clicable then
        local area = ancho * alto
        if not mejorArea or area <= mejorArea then
          mejor = nodo
          mejorArea = area
        end
      end
    end
    local n = 0
    pcall(function() n = nodo.getChildCount() end)
    for i = 0, n - 1 do
      local hijo = nil
      pcall(function() hijo = nodo.getChild(i) end)
      if hijo then recorrer(hijo, nivel + 1) end
    end
  end

  local ventanas = nil
  pcall(function() ventanas = service.getWindows() end)

  -- Primero las ventanas de superposicion de accesibilidad (tipo 4), donde
  -- viven los plugins; si no aparece nada, se revisan todas.
  if ventanas then
    local total = 0
    pcall(function() total = ventanas.size() end)
    for pasada = 1, 2 do
      for i = 0, total - 1 do
        local w = nil
        pcall(function() w = ventanas.get(i) end)
        if w then
          local tipo = -1
          pcall(function() tipo = w.getType() end)
          if (pasada == 1 and tipo == 4) or (pasada == 2) then
            local raiz = nil
            pcall(function() raiz = w.getRoot() end)
            if raiz then recorrer(raiz, 0) end
          end
        end
      end
      if mejor then return mejor end
    end
  end

  local raizActiva = nil
  pcall(function() raizActiva = service.getRootInActiveWindow() end)
  if raizActiva then recorrer(raizActiva, 0) end
  return mejor
end

-- Clic por posicion con reintentos (para plugins y otras apps).
local function clicPorPosicion()
  for intento = 1, REINTENTOS_POR_CLIC do
    local objetivo = buscarPorPosicion(cordenadaX, cordenadaY)
    if not objetivo then
      local nodoFresco = nil
      pcall(function()
        nodoFresco = service.findFocus(AccessibilityNodeInfo.FOCUS_ACCESSIBILITY)
      end)
      if nodoFresco then objetivo = buscarNodoClicable(nodoFresco) end
    end
    if objetivo and clicSobreNodo(objetivo) then return true end
    Thread.sleep(15)
  end
  return false
end

-- ==========================================================
-- 6. PERSISTENCIA DE DATOS
-- ==========================================================
local primerUso = prefsAutoClicker.getBoolean("primerUsoCompletado", false)
local clicsGuardados = prefsAutoClicker.getInt("ultimosClics", 500)

-- ==========================================================
-- 7. MOTOR AISLADO DE RAFAGA (Anti-Lag + Boton de Panico)
-- ==========================================================
local function iniciarMotorRafaga(totalClics)
  if totalClics <= 0 then
    service.speak("La cantidad de clics debe ser mayor que cero.")
    return
  end

  _G.LSAccesible_Rafaga_Activa = true

  local miRunnable = Runnable({
    run = function()
      local generadorTonos = ToneGenerator(AudioManager.STREAM_MUSIC, 100)
      local canceladoPorPantalla = false

      local clicsEnviados = 0
      local clicsFallidos = 0
      local fallosSeguidos = 0
      local botonPerdido = false

      generadorTonos.startTone(ToneGenerator.TONE_PROP_BEEP, 100)
      Thread.sleep(150)

      local hito10 = math.floor(totalClics * 0.1)
      local hito20 = math.floor(totalClics * 0.2)
      local hito30 = math.floor(totalClics * 0.3)
      local hito40 = math.floor(totalClics * 0.4)
      local hito50 = math.floor(totalClics * 0.5)
      local hito60 = math.floor(totalClics * 0.6)
      local hito70 = math.floor(totalClics * 0.7)
      local hito80 = math.floor(totalClics * 0.8)
      local hito90 = math.floor(totalClics * 0.9)

      local ok, err = pcall(function()
        for i = 1, totalClics do
          if not _G.LSAccesible_Rafaga_Activa then break end

          if not powerManager.isInteractive() then
            _G.LSAccesible_Rafaga_Activa = false
            canceladoPorPantalla = true
            generadorTonos.startTone(ToneGenerator.TONE_PROP_ACK, 200)
            break
          end

          local pausa = PAUSA_PLUGIN

          if esTikTok then
            -- TikTok: toque por coordenadas
            local okc = pcall(function() service.click(cordenadaX, cordenadaY) end)
            if okc then
              clicsEnviados = clicsEnviados + 1
            else
              clicsFallidos = clicsFallidos + 1
            end
            pausa = PAUSA_TIKTOK
          else
            -- Plugins y otras apps: clic por posicion
            if clicPorPosicion() then
              clicsEnviados = clicsEnviados + 1
              fallosSeguidos = 0
            else
              clicsFallidos = clicsFallidos + 1
              fallosSeguidos = fallosSeguidos + 1
              pausa = PAUSA_FALLO
              if fallosSeguidos >= FALLOS_MAXIMOS then
                botonPerdido = true
                break
              end
            end
          end

          if i == hito10 or i == hito20 or i == hito30 or i == hito40 or i == hito60 or i == hito70 or i == hito80 or i == hito90 then
            generadorTonos.startTone(ToneGenerator.TONE_PROP_BEEP, 50)
          end

          if i == hito50 then
            if powerManager.isInteractive() then
              service.speak("50%")
            end
          end

          if i % 500 == 0 and i < totalClics then
            Thread.sleep(1000)
          else
            Thread.sleep(pausa)
          end
        end

        -- Espera final para que el ultimo toque termine de registrarse
        if _G.LSAccesible_Rafaga_Activa and not botonPerdido then
          Thread.sleep(ESPERA_FINAL)
        end
      end)

      generadorTonos.release()

      Thread.sleep(500)
      pcall(function() java.lang.System.gc() end)

      if _G.LSAccesible_Rafaga_Activa or canceladoPorPantalla then
        _G.LSAccesible_Rafaga_Activa = false
        if ok and not canceladoPorPantalla then
          local resumen = "Rafaga terminada. " .. clicsEnviados .. " de " .. totalClics .. " clics enviados."
          if clicsFallidos > 0 then
            resumen = resumen .. " " .. clicsFallidos .. " fallaron."
          end
          if botonPerdido then
            resumen = "Rafaga detenida: el boton dejo de responder. " .. resumen
          end
          service.speak(resumen .. " Desarrollado por LS Accesible.")
        end
      end
    end
  })

  local miHilo = Thread(miRunnable)
  miHilo.start()
end

-- ==========================================================
-- 8. FUNCION ENRUTADORA: MENU O EJECUCION DIRECTA
-- ==========================================================
local function mostrarMenuOIniciar()
  if esTikTok then
    iniciarMotorRafaga(clicsGuardados)
    return
  end

  local colorFondo = 0xFF000000
  local colorTexto = 0xFFFFFFFF
  local colorCajasTexto = 0xFF222222
  local colorBotonTelegram = 0xFF0088CC
  local colorBotonWhatsApp = 0xFF25D366

  local layout = LinearLayout(context)
  layout.setOrientation(LinearLayout.VERTICAL)
  layout.setPadding(40, 30, 40, 30)
  layout.setBackgroundColor(colorFondo)

  local headerLayout = LinearLayout(context)
  headerLayout.setOrientation(LinearLayout.HORIZONTAL)
  headerLayout.setGravity(Gravity.CENTER_VERTICAL)
  layout.addView(headerLayout)

  local txtTitulo = TextView(context)
  txtTitulo.setText("LS Rafaga")
  txtTitulo.setTextSize(20)
  txtTitulo.setTextColor(colorTexto)
  txtTitulo.setLayoutParams(LinearLayout.LayoutParams(0, -2, 1.0))
  headerLayout.addView(txtTitulo)

  local alerta = nil

  -- Abre un enlace externo y cierra los dialogos
  local function abrirEnlace(url, dialogoAjustes)
    pcall(function()
      local intent = Intent(Intent.ACTION_VIEW, Uri.parse(url))
      intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
      intent.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
      context.startActivity(intent)

      if dialogoAjustes then dialogoAjustes.dismiss() end
      if alerta then alerta.dismiss() end
    end)
  end

  local btnAjustes = Button(context)
  btnAjustes.setText("Ajustes")
  btnAjustes.setTextColor(colorTexto)
  btnAjustes.setBackgroundColor(0xFF444444)
  btnAjustes.onClick = function(v)
    local layoutAjustes = LinearLayout(context)
    layoutAjustes.setOrientation(LinearLayout.VERTICAL)
    layoutAjustes.setPadding(40, 40, 40, 40)
    layoutAjustes.setBackgroundColor(colorFondo)

    local dialogoAjustes = nil

    local btnTelegram = Button(context)
    btnTelegram.setText("Unirse a LS Accesible")
    btnTelegram.setTextColor(colorTexto)
    btnTelegram.setBackgroundColor(colorBotonTelegram)
    btnTelegram.setPadding(30, 30, 30, 30)
    btnTelegram.onClick = function(v2)
      abrirEnlace("https://t.me/Accesiblels", dialogoAjustes)
    end
    layoutAjustes.addView(btnTelegram)

    local btnWhatsApp = Button(context)
    btnWhatsApp.setText("Contáctate con el desarrollador Luis Omar")
    btnWhatsApp.setTextColor(colorTexto)
    btnWhatsApp.setBackgroundColor(colorBotonWhatsApp)
    btnWhatsApp.setPadding(30, 30, 30, 30)
    btnWhatsApp.onClick = function(v3)
      abrirEnlace("https://wa.me/51904678907", dialogoAjustes)
    end
    layoutAjustes.addView(btnWhatsApp)

    local btnActualizar = Button(context)
    btnActualizar.setText("Buscar actualizaciones")
    btnActualizar.setTextColor(colorTexto)
    btnActualizar.setBackgroundColor(0xFF444444)
    btnActualizar.setPadding(30, 30, 30, 30)
    btnActualizar.onClick = function(v4)
      service.speak("Buscando actualizaciones.")
      ejecutarRevision(false, function(res, nuevaVersion)
        if res == "instalada" then
          service.speak("Actualizacion instalada. Version " .. textoVersion(nuevaVersion) .. ". Cierra y vuelve a ejecutar el plugin para usarla.")
        elseif res == "actual" then
          local enUso = math.max(VERSION_LOCAL, prefsAutoClicker.getInt("versionActualizacion", 0))
          service.speak("Ya tienes la ultima version, la " .. textoVersion(enUso) .. ".")
        elseif res == "sinconexion" then
          service.speak("No se pudo conectar. Detalle: " .. resumirError(nuevaVersion))
        else
          service.speak("No se pudo instalar la actualizacion. Detalle: " .. resumirError(nuevaVersion))
        end
      end)
    end
    layoutAjustes.addView(btnActualizar)

    local alertaAjustes = AlertDialog.Builder(context)
    alertaAjustes.setTitle("Ajustes - version " .. textoVersion(VERSION_LOCAL))
    alertaAjustes.setView(layoutAjustes)
    alertaAjustes.setPositiveButton("Cerrar", nil)
    dialogoAjustes = alertaAjustes.create()
    if dialogoAjustes.getWindow() then dialogoAjustes.getWindow().setType(WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY) end
    dialogoAjustes.show()
  end
  headerLayout.addView(btnAjustes)

  local espaciador = TextView(context)
  espaciador.setHeight(30)
  layout.addView(espaciador)

  -- Cantidad de clics
  local labelClics = TextView(context)
  labelClics.setText("Cantidad total de clics:")
  labelClics.setPadding(0, 10, 0, 10)
  labelClics.setTextColor(colorTexto)
  layout.addView(labelClics)

  local inputClics = EditText(context)
  inputClics.setInputType(InputType.TYPE_CLASS_NUMBER)
  inputClics.setText(tostring(clicsGuardados))
  inputClics.setTextColor(colorTexto)
  inputClics.setBackgroundColor(colorCajasTexto)
  layout.addView(inputClics)

  pcall(function()
    inputClics.setSelection(inputClics.getText().length())
  end)

  -- Tiempo estimado
  local labelResultadoTiempo = TextView(context)
  labelResultadoTiempo.setPadding(0, 30, 0, 10)
  labelResultadoTiempo.setTextColor(colorTexto)
  layout.addView(labelResultadoTiempo)

  local txtFirma = TextView(context)
  txtFirma.setText("Desarrollado por: LS Accesible")
  txtFirma.setPadding(0, 20, 0, 0)
  txtFirma.setTextColor(colorTexto)
  layout.addView(txtFirma)

  local function actualizarTiempoEstimado()
    local totalClics = tonumber(inputClics.getText().toString()) or 0

    local descansos = totalClics > 500 and math.floor((totalClics - 1) / 500) or 0
    local tiempoTotalMs = (totalClics * PAUSA_PLUGIN) + (descansos * 1000)
    local totalSegundos = math.floor(tiempoTotalMs / 1000)

    local textoTiempo = ""

    if totalSegundos < 60 then
      textoTiempo = totalSegundos .. " segundos"
    elseif totalSegundos < 3600 then
      textoTiempo = math.floor(totalSegundos / 60) .. " minutos y " .. (totalSegundos % 60) .. " segundos"
    else
      local horas = math.floor(totalSegundos / 3600)
      local minutosRestantes = math.floor((totalSegundos % 3600) / 60)
      textoTiempo = horas .. " hora(s) y " .. minutosRestantes .. " minuto(s)"
    end

    if totalClics == 0 then
      labelResultadoTiempo.setText("Tiempo estimado: 0 segundos.")
    else
      labelResultadoTiempo.setText("Tiempo estimado: " .. textoTiempo)
    end
  end

  local asignadorCambios = luajava.createProxy("android.text.TextWatcher", {
    afterTextChanged = function(s) pcall(actualizarTiempoEstimado) end,
    beforeTextChanged = function(s, start, count, after) end,
    onTextChanged = function(s, start, before, count) end
  })
  inputClics.addTextChangedListener(asignadorCambios)
  pcall(actualizarTiempoEstimado)

  local function guardarClics()
    local total = tonumber(inputClics.getText().toString()) or 500
    local editor = prefsAutoClicker.edit()
    editor.putInt("ultimosClics", total)
    editor.apply()
    return total
  end

  local builder = AlertDialog.Builder(context)
  builder.setView(layout)

  builder.setPositiveButton("Guardar Configuracion", DialogInterface.OnClickListener({
    onClick = function(dialog, which)
      guardarClics()
      service.speak("Configuracion guardada.")
    end
  }))

  builder.setNeutralButton("Ejecutar aqui", DialogInterface.OnClickListener({
    onClick = function(dialog, which)
      local totalClics = guardarClics()
      iniciarMotorRafaga(totalClics)
    end
  }))

  builder.setNegativeButton("Cancelar", DialogInterface.OnClickListener({
    onClick = function(dialog, which) dialog.dismiss() end
  }))

  alerta = builder.create()
  if alerta.getWindow() then alerta.getWindow().setType(WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY) end
  alerta.show()

  pcall(function()
    local colorTextoBotones = 0xFFFFFFFF

    local btnPositivo = alerta.getButton(DialogInterface.BUTTON_POSITIVE)
    if btnPositivo then
      btnPositivo.setBackgroundColor(0xFF4CAF50)
      btnPositivo.setTextColor(colorTextoBotones)
    end

    local btnNeutral = alerta.getButton(DialogInterface.BUTTON_NEUTRAL)
    if btnNeutral then
      btnNeutral.setBackgroundColor(0xFF03A9F4)
      btnNeutral.setTextColor(colorTextoBotones)
    end

    local btnNegativo = alerta.getButton(DialogInterface.BUTTON_NEGATIVE)
    if btnNegativo then
      btnNegativo.setBackgroundColor(0xFFF44336)
      btnNegativo.setTextColor(colorTextoBotones)
    end
  end)
end

-- ==========================================================
-- 9. FLUJO PRINCIPAL DE EJECUCION (Logica de Arranque)
-- ==========================================================
if not primerUso then
  local textoBienvenida = [[¡Bienvenido a LS Rafaga! 🚀

Este es tu nuevo auto clicker de alta precision, creado especialmente para los Live de TikTok.

¿Como se usa?
Para echarlo a andar, hazle clic al nombre del anfitrion para abrir su menu de perfil, donde aparece el boton de "Me gusta". Enfoca ese boton y ejecuta el plugin fuera de TikTok para elegir cuantos clics quieres dar y ver el tiempo estimado.

Una vez configurado, cuando estes dentro de un Live, solo vuelve a enfocar ese mismo boton y ejecuta el plugin: se activara al instante con tu ultima configuracion, sin mostrar menus molestos.

Sistema de alertas por sonido y Seguridad:
El plugin emite un sonido al arrancar, da un ligero pitido cada 10% de progreso, te avisa con voz al llegar al 50% y al terminar te dice cuantos clics envio. 
BOTON DE PANICO: Si necesitas detener la rafaga de emergencia y el lector no responde, simplemente apaga la pantalla de tu telefono con el boton fisico. El plugin se detendra al instante.

Recomendaciones para un mejor uso:
Rafagas moderadas: Lo ideal es configurar tandas de 500 a 1000 clics. Asi la herramienta trabaja de forma fluida.
Evita los excesos: No abuses mandando cifras exageradas. Si le metes demasiados clics muy seguido, el algoritmo de TikTok puede dejar de registrar tus "Me gusta".

¿Te gusto la herramienta? Puedes unirte a nuestro canal de Telegram desde el boton de Ajustes para estar al pendiente de las actualizaciones.

Pulsa "Aceptar" para empezar. Desarrollado por LS Accesible.]]

  local alertBienvenida = AlertDialog.Builder(context)
  alertBienvenida.setTitle("Informacion Importante")
  alertBienvenida.setMessage(textoBienvenida)
  alertBienvenida.setCancelable(false)
  alertBienvenida.setPositiveButton("Aceptar", DialogInterface.OnClickListener({
    onClick = function(dialog, which)
      local editor = prefsAutoClicker.edit()
      editor.putBoolean("primerUsoCompletado", true)
      editor.apply()
      mostrarMenuOIniciar()
    end
  }))
  local dialog = alertBienvenida.create()
  if dialog.getWindow() then dialog.getWindow().setType(WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY) end
  dialog.show()
else
  mostrarMenuOIniciar()
end

return true
