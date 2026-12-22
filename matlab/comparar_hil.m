function comparar_hil()
% COMPARAR_HIL  Compara iL y vC de tres fuentes en una sola grafica:
%   1) PLECS                     (plecs_data.csv: t, iL, vC, pulso)
%   2) HIL interno (scope.py)    (captura_*.csv: t_s,iL_A,vC_V,gate)
%   3) Osciloscopio Tek          (TEK*.CSV: CH1 compuerta, CH2 iL, CH3 vC-AC)
%
% Las senales de JB2/JB3 son flujos de bits (sigma-delta): aqui se
% convierten a voltaje con un filtro pasa-bajas digital de fase cero
% (Butterworth 2o orden, equivale al RC externo) y se escalan a A y V.
% Las tres fuentes se alinean por el flanco de subida de la compuerta,
% se pliegan en UN periodo PWM y se promedian los periodos.
%
% Uso: copia este archivo a la carpeta con los CSV, edita configuracion()
%      y ejecuta   >> comparar_hil
% No necesita toolboxes (solo MATLAB base, R2016b o mas nuevo).

cfg = configuracion();

%% ---------------- 1) Cargar y plegar cada fuente -----------------
phi = (0:cfg.dphi:cfg.T_pwm-cfg.dphi)';          % rejilla de fase comun

% --- PLECS
M = leer_plecs_cola(fullfile(cfg.dir,cfg.f_plecs), cfg.plecs_bytes);
[te,~,~] = bordes_subida(M(:,1), M(:,4));
t0 = fase_t0(te, cfg.T_pwm);
PL.il = plegar(M(:,1), M(:,2), t0, cfg.T_pwm, phi, cfg.plecs_periodos);
PL.vc = plegar(M(:,1), M(:,3), t0, cfg.T_pwm, phi, cfg.plecs_periodos);
PL.g  = plegar(M(:,1), M(:,4), t0, cfg.T_pwm, phi, cfg.plecs_periodos);

% --- HIL interno (scope.py)
S = leer_numeros_csv(fullfile(cfg.dir,cfg.f_scope));   % t, iL, vC, gate
[te,~,~] = bordes_subida(S(:,1), S(:,4));
t0 = fase_t0(te, cfg.T_pwm);
FP.il = plegar(S(:,1), S(:,2), t0, cfg.T_pwm, phi, Inf);
FP.vc = plegar(S(:,1), S(:,3), t0, cfg.T_pwm, phi, Inf);
FP.g  = plegar(S(:,1), S(:,4), t0, cfg.T_pwm, phi, Inf);

% --- Osciloscopio Tek (una o varias capturas; cada fila de cfg.tek)
TK.il = []; TK.vc = []; TK.g = [];
nset = size(cfg.tek,1);
raw = struct();
for s = 1:nset
    [t , g ] = leer_tek(fullfile(cfg.dir, cfg.tek{s,1}));   % CH1 compuerta
    [t2, v2] = leer_tek(fullfile(cfg.dir, cfg.tek{s,2}));   % CH2 iL
    [t3, v3] = leer_tek(fullfile(cfg.dir, cfg.tek{s,3}));   % CH3 vC AC
    fprintf('Tek set %d: muestras CH1=%d CH2=%d CH3=%d\n', s, numel(t), numel(t2), numel(t3));
    n3 = min([numel(t) numel(t2) numel(t3)]);
    if n3 < 10
        error('No se leyeron datos de los archivos Tek del set %d (revisa nombres y carpeta cfg.dir).', s);
    end
    t = t(1:n3); g = g(1:n3); v2 = v2(1:n3); v3 = v3(1:n3); t2 = t2(1:n3); t3 = t3(1:n3);
    if any(abs(t-t2) > 1e-9) || any(abs(t-t3) > 1e-9)
        warning('Los tiempos de %s no coinciden con CH2/CH3: revisa que sean la misma captura.', cfg.tek{s,1});
    end
    dt = median(diff(t));
    [te,lo,hi] = bordes_subida(t, g);      % niveles reales de 0 y 3.3 V
    t0 = fase_t0(te, cfg.T_pwm);           % t=0 del archivo ya no importa
    d2 = (v2-lo)/(hi-lo);                  % 0..1  (densidad de unos)
    d3 = (v3-lo)/(hi-lo);
    il_t = cfg.esc_il * filtro_pb(d2, dt, cfg.fc_il, cfg.orden);   % A
    vc_t = filtro_pb(d3, dt, cfg.fc_vc, cfg.orden) / cfg.gan_vc;   % V (AC)
    TK.il = [TK.il; plegar(t, il_t, t0, cfg.T_pwm, phi, Inf)];
    TK.vc = [TK.vc; plegar(t, vc_t, t0, cfg.T_pwm, phi, Inf)];
    TK.g  = [TK.g ; plegar(t, (g-lo)/(hi-lo), t0, cfg.T_pwm, phi, Inf)];
    if s==1, raw.t=t; raw.g=g; raw.v2=v2; raw.v3=v3; raw.il=il_t; raw.vc=vc_t; end
end

%% ---------------- 2) Curvas medias (y dispersion) ------------------
mPL.il = mean(PL.il,1)';  mPL.vc = mean(PL.vc,1)';  mPL.g = mean(PL.g,1)';
mFP.il = mean(FP.il,1)';  mFP.vc = mean(FP.vc,1)';  mFP.g = mean(FP.g,1)';
mTK.il = mean(TK.il,1)';  mTK.vc = mean(TK.vc,1)';  mTK.g = mean(TK.g,1)';
sTK.il = std(TK.il,0,1)';

% vC: la parte DC se quita en las tres (Tek solo ve el rizo)
mPL.vac = mPL.vc - mean(mPL.vc);
mFP.vac = mFP.vc - mean(mFP.vc);
mTK.vac = mTK.vc - mean(mTK.vc);

if cfg.quitar_offset_il      % opcional: iguala la media de iL de Tek a PLECS
    off = mean(mTK.il) - mean(mPL.il);
    mTK.il = mTK.il - off;
    fprintf('Offset DC de iL (Tek) quitado: %+.4f A\n', off);
end

%% ---------------- 3) Tabla de resultados ---------------------------
fprintf('\n%-26s %5s %8s %8s %8s %8s %9s | %8s %9s\n', ...
    'Fuente','n','iL med','iL min','iL max','iL pp','err_forma','vC pp mV','err_V mV');
fila('PLECS',               size(PL.il,1), mPL, mPL, phi);
fila('HIL interno (scope.py)', size(FP.il,1), mFP, mPL, phi);
fila('Osciloscopio Tek',    size(TK.il,1), mTK, mPL, phi);
fprintf('vC medio (DC):  PLECS %.5f V | HIL %.5f V | Tek: no medible (solo AC)\n', ...
    mean(mPL.vc), mean(mFP.vc));
fprintf('Periodo PWM usado: %.4f us   (f = %.3f kHz)\n', cfg.T_pwm*1e6, 1e-3/cfg.T_pwm);
fprintf('Compuerta: duty PLECS %.4f | HIL %.4f | Tek %.4f\n', ...
    mean(mPL.g>0.5), mean(mFP.g>0.5), mean(mTK.g>0.5));

%% ---------------- 4) Graficas -------------------------------------
cPL=[0 0 0]; cFP=[0.00 0.45 0.74]; cTK=[0.85 0.33 0.10];
x = phi*1e6;

% Figura 1: se repiten cfg.n_rizos periodos; leyendas ARRIBA (fuera del eje)
% para que los tres ejes tengan exactamente el mismo ancho y escala de tiempo.
nr = cfg.n_rizos;  Tus = cfg.T_pwm*1e6;
xt = x(:) + (0:nr-1)*Tus;  xt = xt(:);          % tiempo en us, nr periodos
rep = @(v) repmat(v(:), nr, 1);                  % repite la forma de onda

f1 = figure('Name','Comparacion iL y vC','Color','w','Position',[100 60 900 820]);
ax1 = subplot(3,1,1); hold on; grid on;
plot(xt,rep(mPL.g),'Color',cPL,'LineWidth',1.5);
plot(xt,rep(mFP.g),'--','Color',cFP,'LineWidth',1.5);
plot(xt,rep(mTK.g),'Color',cTK,'LineWidth',1);
ylabel('Compuerta (0-1)'); ylim([-0.1 1.2]);
legend('PLECS','HIL interno','Tek CH1','Location','northoutside','Orientation','horizontal');

ax2 = subplot(3,1,2); hold on; grid on;
fill([xt; flipud(xt)],[rep(mTK.il+sTK.il); flipud(rep(mTK.il-sTK.il))], cTK, ...
     'FaceAlpha',0.2,'EdgeColor','none','HandleVisibility','off');
plot(xt,rep(mPL.il),'Color',cPL,'LineWidth',1.8);
plot(xt,rep(mFP.il),'--','Color',cFP,'LineWidth',1.8);
plot(xt,rep(mTK.il),'Color',cTK,'LineWidth',1.8);
ylabel('iL (A)');
legend('PLECS','HIL interno (scope.py)','Osciloscopio Tek (filtrado)','Location','northoutside','Orientation','horizontal');

ax3 = subplot(3,1,3); hold on; grid on;
plot(xt,1e3*rep(mPL.vac),'Color',cPL,'LineWidth',1.8);
plot(xt,1e3*rep(mFP.vac),'--','Color',cFP,'LineWidth',1.8);
plot(xt,1e3*rep(mTK.vac),'Color',cTK,'LineWidth',1.8);
ylabel('Rizo de vC (mV)'); xlabel('Tiempo desde el primer flanco de subida (\mus)');
legend('PLECS','HIL interno','Osciloscopio Tek','Location','northoutside','Orientation','horizontal');

linkaxes([ax1 ax2 ax3],'x'); xlim(ax1,[0 nr*Tus]);
% mismo ancho y posicion horizontal exactos en los tres ejes
p = get(ax3,'Position');
for a = [ax1 ax2]
    q = get(a,'Position'); q(1) = p(1); q(3) = p(3); set(a,'Position',q);
end
saveas(f1, fullfile(cfg.dir,'comparacion_iL_vC.png'));

% Diferencias contra PLECS
f2 = figure('Name','Error contra PLECS','Color','w','Position',[150 120 900 520]);
subplot(2,1,1); hold on; grid on;
plot(x,1e3*(mFP.il-mPL.il),'--','Color',cFP,'LineWidth',1.5);
plot(x,1e3*(mTK.il-mPL.il),'Color',cTK,'LineWidth',1.5);
ylabel('\Delta iL (mA)'); legend('HIL - PLECS','Tek - PLECS','Location','eastoutside');
subplot(2,1,2); hold on; grid on;
plot(x,1e3*(mFP.vac-mPL.vac),'--','Color',cFP,'LineWidth',1.5);
plot(x,1e3*(mTK.vac-mPL.vac),'Color',cTK,'LineWidth',1.5);
ylabel('\Delta vC (mV)'); xlabel('\mus'); legend('HIL - PLECS','Tek - PLECS','Location','eastoutside');
saveas(f2, fullfile(cfg.dir,'comparacion_error.png'));

% Efecto del filtro sobre la captura Tek (primera)
f3 = figure('Name','Filtro: crudo vs filtrado','Color','w','Position',[200 160 900 700]);
tt = (raw.t-raw.t(1))*1e6; ventana = tt<=30;      % 3 periodos
subplot(3,1,1); plot(tt(ventana),raw.g(ventana),'k'); grid on; ylabel('CH1 compuerta (V)');
subplot(3,1,2); hold on; grid on;
plot(tt(ventana),raw.v2(ventana),'Color',[0.8 0.8 0.8]);
yyaxis right; plot(tt(ventana),raw.il(ventana),'Color',cTK,'LineWidth',1.5); ylabel('iL filtrada (A)');
yyaxis left;  ylabel('CH2 crudo (V)');
subplot(3,1,3); hold on; grid on;
plot(tt(ventana),raw.v3(ventana),'Color',[0.8 0.8 0.8]);
yyaxis right; plot(tt(ventana),1e3*raw.vc(ventana),'Color',cTK,'LineWidth',1.5); ylabel('vC AC filtrada (mV)');
yyaxis left;  ylabel('CH3 crudo (V)'); xlabel('t (\mus)');
saveas(f3, fullfile(cfg.dir,'comparacion_filtro.png'));

%% ---------------- 5) Guardar formas de onda ------------------------
fn = fullfile(cfg.dir,'comparacion_formas_onda.csv');
fid = fopen(fn,'w');
fprintf(fid,'fase_us,iL_plecs_A,iL_hil_A,iL_tek_A,vCac_plecs_V,vCac_hil_V,vCac_tek_V\n');
for k = 1:numel(phi)
    fprintf(fid,'%.4f,%.6f,%.6f,%.6f,%.8f,%.8f,%.8f\n', x(k), ...
        mPL.il(k),mFP.il(k),mTK.il(k),mPL.vac(k),mFP.vac(k),mTK.vac(k));
end
fclose(fid);
fprintf('\nGuardado: %s\n', fn);
end

%% =====================================================================
function cfg = configuracion()
cfg.dir        = 'C:\Users\Erick Negrete\Desktop\HIL - Basys3';   % carpeta de los archivos
cfg.f_scope    = 'captura_ripple_mi_prueba.csv';
cfg.f_plecs    = 'plecs_data.csv';
% Una fila por captura Tek: {CH1 compuerta, CH2 iL, CH3 vC}.
% Para promediar varias capturas agrega filas:  ...; 'TEK0011.CSV','TEK0012.CSV','TEK0013.CSV'}
cfg.tek = { 'TEK0008.CSV','TEK0009.CSV','TEK0010.CSV' };

cfg.T_pwm      = 10.08e-6;   % periodo PWM = PWM_PERIOD*10 ns (1008 -> 10.08 us)
cfg.dphi       = 40e-9;      % paso de la rejilla de fase
cfg.n_rizos    = 4;          % periodos mostrados en la Figura 1
cfg.plecs_bytes    = 3e6;    % se lee solo la cola del archivo de PLECS
cfg.plecs_periodos = 20;     % periodos de PLECS usados (regimen permanente)

% Filtro digital que sustituye al RC (Butterworth, fase cero)
cfg.fc_il   = 7e5;           % Hz. Mas bajo = menos ruido, pico a pico mas chico
cfg.fc_vc   = 7e5;           % Hz
cfg.orden   = 2;             % 1 o 2
% Escalas del hardware (buck_hil.v v3)
cfg.esc_il  = 2.0;           % iL = 2 A * (densidad de unos)   (1.65 V/A)
cfg.gan_vc  = 32;            % densidad_AC = 32 * vC_AC  (106 V/V sobre 3.3 V)
cfg.quitar_offset_il = false;% true: quita el offset DC de iL (solo comparar forma)
end

%% =====================================================================
function M = leer_numeros_csv(fn)
% CSV con 1 linea de encabezado y columnas numericas
fid = fopen(fn,'r'); fgetl(fid);
C = textscan(fid,'%f%f%f%f','Delimiter',',','CollectOutput',true);
fclose(fid); M = C{1};
end

function M = leer_plecs_cola(fn, nbytes)
% Lee solo los ultimos nbytes del CSV (el archivo completo pesa >100 MB)
fid = fopen(fn,'r');
fseek(fid,0,'eof'); sz = ftell(fid);
fseek(fid,-min(sz,nbytes),'eof');
fgetl(fid);                         % descarta encabezado o linea cortada
txt = fread(fid,Inf,'*char')'; fclose(fid);
C = textscan(txt,'%f%f%f%f','Delimiter',',','CollectOutput',true);
M = C{1};
end

function [t,y] = leer_tek(fn)
% TDS2014B: columnas 4 (tiempo) y 5 (voltaje) en TODAS las lineas
fid = fopen(fn,'r');
if fid < 0, error('No se pudo abrir %s (revisa cfg.dir y el nombre).', fn); end
txt = fread(fid,Inf,'*char')'; fclose(fid);
lns = regexp(txt,'\r\n|\r|\n','split');      % admite cualquier fin de linea
t = nan(numel(lns),1); y = nan(numel(lns),1);
for k = 1:numel(lns)
    c = strsplit(lns{k},',','CollapseDelimiters',false);   % las comas vacias cuentan
    if numel(c) >= 5
        t(k) = str2double(c{4}); y(k) = str2double(c{5});
    end
end
ok = ~isnan(t) & ~isnan(y);
t = t(ok); y = y(ok);
end

function [te,lo,hi] = bordes_subida(t,g)
% Instantes (interpolados) en que la compuerta cruza el nivel medio hacia arriba
s = sort(g); n = numel(s);
lo = s(max(1,round(0.05*n))); hi = s(max(1,round(0.95*n)));
mid = (lo+hi)/2;
i = find(g(1:end-1) < mid & g(2:end) >= mid);
te = t(i) + (mid-g(i))./(g(i+1)-g(i)).*(t(i+1)-t(i));
end

function t0 = fase_t0(te,T)
% Fase del primer flanco con periodo T fijo (promedia todos los flancos)
k  = round((te-te(1))/T);
t0 = mean(te - k*T);
end

function y = filtro_pb(x, dt, fc, orden)
% Pasa-bajas Butterworth bilineal, fase cero (adelante y atras). Sin toolboxes.
% Con fase cero la atenuacion a fc es de 6 dB.
wc = tan(pi*fc*dt);
if orden == 1
    b = [wc wc]/(1+wc);          a = [1 (wc-1)/(1+wc)];
else
    nr = 1/(1+sqrt(2)*wc+wc^2);
    b = [wc^2 2*wc^2 wc^2]*nr;   a = [1 2*(wc^2-1)*nr (1-sqrt(2)*wc+wc^2)*nr];
end
x = x(:); xm = mean(x); x = x - xm;
n = min(numel(x)-1, round(3/(fc*dt)));          % relleno para los bordes
xp = [2*x(1)-x(n+1:-1:2); x; 2*x(end)-x(end-1:-1:end-n)];
yp = filter(b,a,xp);
yp = flipud(filter(b,a,flipud(yp)));
y  = yp(n+1:n+numel(x)) + xm;
end

function mat = plegar(t, x, t0, T, phi, nmax)
% Matriz (periodos x fases): x interpolada en t0+k*T+phi para cada periodo completo
t = t(:); x = x(:);
kmin = ceil((t(1)-t0)/T);
kmax = floor((t(end)-phi(end)-t0)/T);
ks = kmin:kmax;
if numel(ks) > nmax, ks = ks(end-nmax+1:end); end
mat = zeros(numel(ks), numel(phi));
for i = 1:numel(ks)
    mat(i,:) = interp1(t, x, t0+ks(i)*T+phi, 'linear')';
end
end

function fila(nombre, n, m, ref, phi) %#ok<INUSD>
ei = m.il - ref.il;  ev = m.vac - ref.vac;
fprintf('%-26s %5d %8.4f %8.4f %8.4f %8.4f %7.1f mA | %8.2f %7.2f mV\n', ...
    nombre, n, mean(m.il), min(m.il), max(m.il), max(m.il)-min(m.il), ...
    1e3*std(ei), 1e3*(max(m.vac)-min(m.vac)), 1e3*sqrt(mean(ev.^2)));
end
