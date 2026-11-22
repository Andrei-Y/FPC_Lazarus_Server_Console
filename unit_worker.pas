unit Unit_Worker;

interface

uses
  Classes, SysUtils, Unit_DB;

type
  { Переносим тип сюда, ПЕРЕД описанием класса }
  TLogEvent = procedure(const AMsg: string) of object;
  THTMLEvent = procedure(const AHtml: string) of object;
  TExtractMode = (emToViewer, emToArtist, emToNetwork);
  TWorkerTask = (wtIdle, wtModeration, wtForecast, wtVacuum);
  TArtistGoal = (agWebSync, agDeepAnalysis);
   TIntStack = array of Integer;

  TServerWorker = class(TThread)
  private
    FDB: TDatabaseModule;
    FOnLog: TLogEvent; // Теперь компилятор знает, что это такое
    FMsgForLog: string;
    AWeight: Integer;
    FMode: TExtractMode; // Скрытое поле режима
    FOnHtml: THTMLEvent; // Ссылка на вывод HTML

    function RenderNodeHTML(AID, ALevel, ALastLevel: Integer;
                            const AContent: string;
                            const AStack: TIntStack; AIsParent: Boolean): string;

    procedure DoLog(const AMsg: string);
    procedure SyncLog;  // Метод для синхронизации ..................................................................................................................
    procedure SyncHtml;
    procedure ArtistDispatcher(AID, ALevel: Integer; const AChrono: string);
   function RenderNodeArtist(AID, ALevel: Integer; const AChrono: string): string;
  protected
    procedure Execute; override;
  public
       FChunk: Boolean;
    FHtmlBuffer: string; // Временный буфер
    FArtistBuffer: string;
        //  поле для хранения лимита:
    FMaxNodes: Integer;
    FMaxDepth: Integer;
        FNextStartID: Integer;
    FSavedStack: string;
        //ДЕЛАЕМ МАССИВ ГЛОБАЛЬНЫМ ПОЛЕМ КЛАССА В ОЗУ:
    TailStack: TIntStack;
    ArtistGoal: TArtistGoal; // Кто нас вызвал?
    constructor Create(ADB: TDatabaseModule; ALogEv: TLogEvent; AHtmlEv: THTMLEvent; AMode: TExtractMode; CreateSuspended: boolean);
    procedure AddMessageTask(AParentID: Integer; AContent: string);
    procedure ExposeSystem( AStrRaw: string);
        function StackToString(const AStack: TIntStack): string;
    procedure StringToStack(const AStr: string);
  end;

  type
  TMapNode = record
    ID, ParentID, Level: Integer;
  end;

implementation


// 1. МЕТОД УПАКОВКИ: Твой быстрый StringBuilder (Green Computing)
function TServerWorker.StackToString(const AStack: TIntStack): string;
var
  j: Integer;
  SB: TStringBuilder;
begin
  Result := '';
  if Length(AStack) = 0 then Exit;
  SB := TStringBuilder.Create;
  try
    for j := 0 to High(AStack) do
    begin
      SB.Append(IntToStr(AStack[j]));
      if j < High(AStack) then SB.Append(',');
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

// 2. МЕТОД РАСПАКОВКИ: Разворачивает прилетевшие запятые '1,5,12' обратно в ОЗУ
procedure TServerWorker.StringToStack(const AStr: string);
var
  List: TStringList;
  j: Integer;
begin
  // Напрямую чистим и заполняем поле текущего объекта класса
  SetLength(TailStack, 0);
  WriteLn(AStr);
  if AStr = '' then Exit;

  List := TStringList.Create;
  try
    List.Delimiter := ',';
    List.StrictDelimiter := True;
    List.DelimitedText := AStr;

    SetLength(TailStack, List.Count);
    for j := 0 to List.Count - 1 do
    begin
      TailStack[j] := StrToIntDef(List[j], 0);
    end;
       WriteLn('Извлекаем'+StackToString(TailStack));
  finally
    List.Free;
  end;
   if (Length(TailStack) > 0) and (TailStack[High(TailStack)] = FNextStartID) then
    begin
      WriteLn(' [ОЗУ ПРЕДОХРАНИТЕЛЬ] Поймано равенство на узле ', FNextStartID, '.  Не Выталкиваем из стека!');
    end;
end;


//function RenderAjaxButton(ANextID: Integer; ASavedStack: string): string;
//begin
//Result :=
//   '<div id="ajax-gate-container" style="text-align:center; margin:20px 0; clear:both; display:block;">' +
//   '  <button onclick="' +
//   '    var oldGate = document.getElementById(''ajax-gate-container'');' +
//   '    if (oldGate) oldGate.id = ''old-gate'';' + // Обезопасили старый ID
//   '    fetch(''/forum_chunk?start=' + IntToStr(ANextID) + '&stack=' + ASavedStack + ''')' +
//   '    .then(r => r.text()).then(html => {' +
//   '       var target = document.getElementById(''old-gate'');' +
//   '       if (target) {' +
//   '         target.insertAdjacentHTML(''beforebegin'', html);' + // Вклеили чанк строго на своё место
//   '         target.remove();' + // Намертво стёрли старую нижнюю кнопку из ОЗУ!
//   '       }' +
//   '    });" ' +
//   '    style="color:#00FFFF; background:#252526; border:1px dashed #555; padding:8px 16px; border-radius:4px; font-weight:bold; cursor:pointer;">' +
//   '     👉 Загрузить еще сообщения' +
//   '  </button>' +
//   '</div>';
//end;

function RenderAjaxButton(ANextID: Integer; ASavedStack: string; AIsLineExtraction: Boolean = False; ACeil: Integer = 0): string;
var
  ModeSuffix: string;
begin
  ModeSuffix := '';
  if AIsLineExtraction then
  begin
    ModeSuffix := '&mode=line_extract';
    // Потолок линии должен переживать пагинацию, иначе на каждом чанке он уползает вверх
    if ACeil > 0 then ModeSuffix := ModeSuffix + '&ceil=' + IntToStr(ACeil);
  end;
  Result :=
    '<div id="ajax-gate-container" style="text-align:center; margin:20px 0; clear:both; display:block;">' +
    '  <button onclick="' +
    '    var oldGate = document.getElementById(''ajax-gate-container'');' +
    '    if (oldGate) oldGate.id = ''old-gate'';' +
    '    fetch(''/forum_chunk?start=' + IntToStr(ANextID) + '&stack=' + ASavedStack + ModeSuffix + ''')' +
   '    .then(r => r.text()).then(html => {' +
   '       var target = document.getElementById(''old-gate'');' +
   '       if (target) {' +
   '         target.insertAdjacentHTML(''beforebegin'', html);' + // Вклеили чанк строго на своё место
   '         target.remove();' + // Намертво стёрли старую нижнюю кнопку из ОЗУ!
   '       }' +
   '    });" ' +
   '    style="color:#00FFFF; background:#252526; border:1px dashed #555; padding:8px 16px; border-radius:4px; font-weight:bold; cursor:pointer;">' +
   '     👉 Загрузить еще сообщения' +
   '  </button>' +
   '</div>';
end;

function RenderMiniWeightButton(ANextID: Integer; ASavedStack: string; AWeight: Integer): string;
var
  ReplyCount: Integer;
  ButtonText: string;
  UniqueGateID: string;
begin
  Result := '';
  ReplyCount := AWeight - 1;
  //if ReplyCount <= 0 then Exit;

  ButtonText := '💬 Развернуть ветку (' + IntToStr(ReplyCount) + ')';
  UniqueGateID := 'branch-gate-' + IntToStr(ANextID);

  Result :=
     '<div id="' + UniqueGateID + '" style="margin-top: -6px; text-align: right; padding-right: 16px; margin-bottom: 12px; clear:both; display:block;">' +
     '  <button onclick="' +
     '    var oldGate = document.getElementById(''' + UniqueGateID + ''');' +
     '    fetch(''/forum_chunk?start=' + IntToStr(ANextID) + '&stack=' + ASavedStack + '&mode=line_extract'')' +
     '    .then(r => r.text()).then(html => {' +
     '       if (oldGate) {' +
     '         oldGate.insertAdjacentHTML(''beforebegin'', html);' +
     '         oldGate.remove();' +
     '       }' +
     '    });" ' +
     '    style="color:#00FFFF; background:#252526; border:1px dashed #555; padding:4px 10px; border-radius:4px; font-size:0.75rem; font-family:monospace; font-weight:bold; cursor:pointer;">' +
     '     ' + ButtonText +
     '  </button>' +
     '</div>';
end;




function TServerWorker.RenderNodeArtist(AID, ALevel: Integer; const AChrono: string): string;
begin
  // Формируем простую строку данных для JavaScript: ID|Уровень|Хроно;
  Result := IntToStr(AID) + '|' + IntToStr(ALevel) + '|' + AChrono + ';';
end;

procedure TServerWorker.ArtistDispatcher(AID, ALevel: Integer; const AChrono: string);
begin
  case ArtistGoal of
    agWebSync:
      // Быстрая подготовка данных для JS
      FArtistBuffer := FArtistBuffer + RenderNodeArtist(AID, ALevel, AChrono);

    agDeepAnalysis:
      // Вызов тяжелых методов аналитики, нейросетей и т.д.
//      PerformDeepAnalysis(AID, ALevel); // для будущего анализа
  end;
end;


  function TServerWorker.RenderNodeHTML(AID, ALevel, ALastLevel: Integer;
                                       const AContent: string;
                                       const AStack: TIntStack; AIsParent: Boolean): string;
var
  S_Prefix, LineColor: string;
  j: Integer;
  TargetParentID: Integer;
  ButtonGateStack: string;
begin
    if AIsParent then
    ButtonGateStack := StackToString(AStack)
  else
    ButtonGateStack := StackToString(AStack) + ',' + IntToStr(AID);
    //////////////////////////////////////////////

  S_Prefix := '';

  for j := 1 to ALevel do
  begin
    if (j - 1 >= 0) and (j - 1 < Length(AStack)) then
      TargetParentID := AStack[j - 1]
    else
      TargetParentID := 0;

    if j < ALevel then
      // 1. Промежуточные синие палочки-ссылки
      S_Prefix := S_Prefix + '<a href="#node_' + IntToStr(TargetParentID) +
                  '" style="color:#4A90E2; text-decoration:none; font-weight:bold;">┊</a>&nbsp;&nbsp;'
    else
      begin
        // 2. Последняя палочка: вычисляем её цвет по твоей изначальной логике
        LineColor := '#00FFFF'; // По умолчанию бирюзовый (нырок)
        if ALevel < ALastLevel then LineColor := '#FF0000'; // Всплытие красным

        // Оставляем красивое раздельное оформление, где палочка красится в нужный цвет,
        // но при этом ВСЁ остается кликабельной ссылкой
        S_Prefix := S_Prefix + '<a href="#node_' + IntToStr(TargetParentID) +
                    '" style="color:' + LineColor + '; text-decoration:none; font-weight:bold;">' +
                    '┊(' + IntToStr(TargetParentID) + ')━&nbsp;</a>';
      end;
  end;
   //ответиь кнопка в карточке
  Result :=
    '<div id="node_' + IntToStr(AID) + '">' +
    '<table border="0" cellpadding="0" cellspacing="0" width="100%"><tr>' +
    '<td valign="top" style="white-space:nowrap;">' + S_Prefix + '</td>' +
    '<td width="100%">' +
      '<div style="color: #6a9955; font-size: 11px; font-weight: bold; margin-bottom: 2px;">ID: ' + IntToStr(AID) + '</div>' +
      '<table border="1" bordercolor="#2d5a27" cellpadding="10" cellspacing="0" width="100%" bgcolor="#3d3d3d" style="border-collapse: collapse;">' +
      '<tr><td>' +
        '<div style="color: #FFFFFF; line-height: 1.4; margin-bottom: 10px;">' + AContent + '</div>' +
        '<div style="border-top: 1px dotted #555; padding-top: 5px; font-size: 11px; display: flex; justify-content: space-between;">' ;
    if Suspended then
      begin
        Result := Result +
             '<a href="/interaction?pid=' + IntToStr(AID) + '&gate_stack=' + ButtonGateStack + '" target="editor-viewport" onclick="if(parent && typeof parent.OpenEditorTab===&apos;function&apos;){parent.OpenEditorTab();}else if(typeof OpenEditorTab===&apos;function&apos;){OpenEditorTab();}" ' +
      '    style="color: #00FFFF; text-decoration: none; font-size: 12px; font-weight: bold; ' +
      '           margin-left: 8px; border-bottom: 1px dashed #00FFFF; cursor: pointer;">' +
      '    ↩ Интеракция' +
      ' </a>' +
      // 2. 🎯 НАШ НОВЫЙ БЕСШУМНЫЙ КОМПАКТНЫЙ ОПЕРАТОР КОПИРОВАНИЯ
             '<button type="button" onclick="navigator.clipboard.writeText(&apos;' + ButtonGateStack + '&apos;);" ' +
             '        style="background: transparent; border: 1px solid #00FFFF; color: #00FFFF; ' +
             '               width: 32px; height: 32px; border-radius: 4px; font-weight: bold; ' +
             '               cursor: pointer; font-size: 14px; outline: none; margin-left: 12px; ' +
             '               display: inline-flex; align-items: center; justify-content: center; vertical-align: middle;">' +
             '   ⧉' +
             '</button>';
      end;
    Result := Result +
            '<a href="/report?id='+IntToStr(AID)+'" style="color:#888; text-decoration:none;">[ Позвать бота ]</a>' +
            '</div>' +
          '</td></tr></table>' +
        '</td></tr></table><br></div>';

end;


constructor TServerWorker.Create(ADB: TDatabaseModule; ALogEv: TLogEvent; AHtmlEv: THTMLEvent; AMode: TExtractMode; CreateSuspended: boolean);
begin
  inherited Create(CreateSuspended);
  FDB := ADB;
  FOnLog := ALogEv;
  FOnHtml := AHtmlEv;
  FMode := AMode; // Запоминаем режим при создании
 // FreeOnTerminate := True;
  // ⚡ ФИКСИРУЕМ ФЛАГ: Если сервер создал воркер в режиме чанка, поле FChunk станет True!
  //FChunk := False;
end;


procedure TServerWorker.SyncHtml;
begin
  if Assigned(FOnHtml) then FOnHtml(FHtmlBuffer);
end;


procedure TServerWorker.AddMessageTask(AParentID: Integer; AContent: string);
var
  NewID: Integer;
  CheckChrono: string;
begin
  // 1. Приземляем
  NewID := FDB.LandingNode(AParentID, AContent);

  if NewID > 0 then
  begin
    // 2. СРАЗУ ПРОВЕРЯЕМ РОДИТЕЛЯ
    CheckChrono := FDB.GetNodeChrono(AParentID);

    // 3. Докладываем в TMemo
    DoLog('ВОРКЕР: Приземлил ID ' + IntToStr(NewID) +
          '. У родителя ' + IntToStr(AParentID) +
          ' Хроно теперь = "' + CheckChrono + '"');
  end
  else
    DoLog('ВОРКЕР: Ошибка приземления к ID ' + IntToStr(AParentID));
end;



procedure TServerWorker.SyncLog;
begin
  // Вызываем событие лога, которое привязано к твоему TMemo
  if Assigned(FOnLog) then FOnLog(FMsgForLog);
end;

procedure TServerWorker.DoLog(const AMsg: string);
begin
  // Просто выводим в консоль Linux напрямую
  WriteLn('[Worker Log] ' + AMsg);
   // 2. Оставляем механизм для совместимости, но БЕЗ Synchronize
  FMsgForLog := AMsg;
end;




procedure TServerWorker.ExposeSystem(AStrRaw: string);
var
  CurrentID, NodeB, NodeT, NodeB_Prev, NodeT_Prev, VisualLevel: Integer;
  Chrono: string;
  StrList, NetParser: TStringList;
  LastLevel: Integer;
  HTML_Acc: TStringBuilder;
  NodeCount: Integer;
  IsParentNode: Boolean;
  AStartID: Integer;
  CountStack: TIntStack;
  FIsLineExtraction: Boolean; // участок обрыва цикла, если извлекалась линия по нажатию кнопки
  FDepthCeiling: Integer; // участок обрыва цикла, если извлекалась линия по нажатию кнопки
  //  ЛОКАЛЬНЫЙ PUSH ДЛЯ ВОРКЕРА
procedure Push(var AStack: TIntStack; const AValue: Integer);
begin
  SetLength(AStack, Length(AStack) + 1);
  AStack[High(AStack)] := AValue;
end;

// ЛОКАЛЬНЫЙ POP ДЛЯ ВОРКЕРА
function Pop(var AStack: TIntStack): Integer;
begin
  Result := 0;
  if Length(AStack) > 0 then
  begin
    Result := AStack[High(AStack)];
    SetLength(AStack, Length(AStack) - 1);
  end;
end;
begin
    NodeCount := 0;
    NetParser := TStringList.Create;
    LastLevel := 0;
    ////////////////////////////////////////////////////////////////////////
    try
      // парсер читает пришедшую строку перехода
    NetParser.Delimiter := '&'; // Разделитель параметров в HTTP-строке (start=11&stack=1,4,7,9)
    NetParser.Text := AStrRaw;
    FIsLineExtraction := (NetParser.Values['mode'] = 'line_extract');//12121212122121212122
    FDepthCeiling := StrToIntDef(NetParser.Values['ceil'], 0);// потолок линии из кнопки (0 = первый чанк линии)
    DoLog('AStrRaw = ??? ' + AStrRaw);
    AStartID := StrToIntDef(NetParser.Values['start'], 0);// Чанк бесшовной подгрузки
    DoLog(' AStartID = ' + IntToStr(AStartID));
    FSavedStack := NetParser.Values['stack'];// Чанк бесшовной подгрузки
    DoLog('>>> Обходим в ' + FSavedStack + ')');

    //  ЗАЩИТА ГЛАВНОЙ СТРАНИЦЫ: Если строка пуста (первый заход), принудительно стартуем с корня 1
    if AStartID = 0 then
    begin
      AStartID := 1;
    end;
  finally
    NetParser.Free;
  end;

          DoLog('>>> Обходим в ' + IntToStr(FNextStartID) + ')');

    if FChunk then // задача этого блока ввести первую карточку в пакет и далее передать его формирование циклу
  begin
    StringToStack(FSavedStack);// распаковываем стёк из строки переданной в качестве параметра
        DoLog('>>> Обходим в ' + FSavedStack + ')');
  // если чанк с модификатором разворота вложения то
  //////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
            // Проверяем наличие нашего текстового штампа-модификатора комментарии выше 12121212122121212122 - перенесли

        if FIsLineExtraction then
    begin
      // Потолок всплытия линии: первый чанк линии считает его сам, следующие берут из кнопки,
      // иначе потолок уползает вверх и съедает родительскую карточку
      if FDepthCeiling <= 0 then FDepthCeiling := Length(TailStack);
    end;
///////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////

  // 3. СДВИГ ПОРШНЯ (СКЛЕЙКА СЛОЕВ НА СТЫКЕ ЧАНКОВ):
  // Работаем строго с твоим полем класса FNextStartID
  if  (Length(TailStack) > 0) and (TailStack[High(TailStack)] = FNextStartID) then
  if FIsLineExtraction then else  begin // если стёк хвостов не пустой и ID последнего равен ID с которого начат обход, то:
    DoLog('>>> Условие проверки выполнено на узле ' + IntToStr(FNextStartID));

    // Выводим головную карточку стыка
    HTML_Acc.Append(RenderNodeHTML(
      AStartID,
      High(TailStack),
      High(TailStack),
      FDB.GetNodeContent(AStartID),
      TailStack,
      True
    ));

    // Извлекаем строку хронологии предшественников
    StrList := TStringList.Create;
    try
      StrList.Delimiter := ',';
      StrList.StrictDelimiter := True;
      StrList.DelimitedText := FDB.GetNodeChrono(AStartID);

      // Сдвигаем поршень старта на предшественника NodeB (индекс 1) через Strings
      if StrList.Count >= 2 then
      begin
        FNextStartID := StrToIntDef(StrList.Strings[1], 0); //  0  - Strings-индекс
        DoLog('>>> Обход сдвинут на предшественника: ' + IntToStr(FNextStartID) + ')');
      end;
    finally
      StrList.Free;
    end;

    // Почистили край массива, учли выведенный узел и погасили детонатор чанка
    SetLength(TailStack, Length(TailStack) - 1);
    Inc(NodeCount);
  end;
    end;

/////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
    CurrentID := AStartID;// [T1] ПЕРВЫЙ ТАКТ ПРОВЕРОК УСЛОВИЙ
    StrList := TStringList.Create;
//    SetLength(TailStack, 0);
          DoLog('--- СТАРТ ФОРМИРОВАНИЯ СТРУКТУРЫ ---');
         {$REGION'ПОДГОТОВКА ПАКЕТА В ДОСТАВКУ'}
    case FMode of
emToViewer:
        begin
    HTML_Acc := TStringBuilder.Create;
    HTML_Acc.Append('<html><body style="font-family:sans-serif; background:#1e1e1e; color:#d4d4d4; padding:15px;">');
        end;
emToArtist:
        begin
        // ПОКА ПУСТО
        end;
        end;
    {$ENDREGION} // КОНЕЦ ПОДГОТОВКИ ПАКЕТА В ДОСТАВКУ
  try
    StrList.Delimiter := '.';
    StrList.StrictDelimiter := True;
    {$REGION 'ЦИКЛ ФОРМИРОВАНИЯ ПАКЕТА СООБЩЕНИЙ'}
    while (CurrentID <> 0) do // Основной цикл//////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////
    begin

  if Terminated then Exit;
      Chrono := FDB.GetNodeChrono(CurrentID);
      StrList.DelimitedText := Chrono;
      if StrList.Count < 3 then Break;
      NodeB := StrToIntDef(StrList[1], 0);//читаем предшественника
      NodeT := StrToIntDef(StrList[2], 0);//читаем конец хвоста
      NodeB_Prev := StrToIntDef(StrList[3], 0); // читаем последователя (Инверсия / Сшивание)
      NodeT_Prev := StrToIntDef(StrList[4], 0); // читаем начало хвоста
      // --- ШАГ 1: НЫРОК ---  НЫРОК --- НЫРОК --- НЫРОК --- НЫРОК --- НЫРОК --- НЫРОК --- НЫРОК --- НЫРОК --- НЫРОК --- НЫРОК --- НЫРОК ---
      if (NodeT <> 0) and
         ((Length(TailStack) = 0) or (TailStack[High(TailStack)] <> CurrentID)) then  //
  //если узел имеет хвост или дышащий стек нырков равен нулю или ID его верхнего элемента не равен ID текущего узла, то производим
         begin
        if (not FIsLineExtraction) and (FMaxDepth > 0) and
           (Length(TailStack) > FMaxDepth) then // лимит глубины абсолютный: глубже FMaxDepth ветку сворачиваем в кнопку
          begin
          //сбрасываем
          FSavedStack := StackToString(TailStack)+ ',' + IntToStr(CurrentID);
          FNextStartID := NodeT;
          HTML_Acc.Append(RenderMiniWeightButton(FNextStartID, FSavedStack, AWeight));
          end else  // в противном случае извлекаем ветку - ныряем
          begin
        DoLog('>>> НЫРОК В ВЕТКУ (из ' + IntToStr(CurrentID) + ')');
        Push(TailStack, CurrentID);// 1 стандартный обход дерева
        Push(CountStack, NodeCount);// 2 парность стека (плоский счётчик карточек не сбрасываем)
        CurrentID := NodeT;// [T1] текущим узлом для обхода назначаем хвост
        Continue;
        end;
        end;

      // --- ШАГ 2: ОПРЕДЕЛЯЕМ ВИЗУАЛЬНЫЙ УРОВЕНЬ (для префикса карточки сообщения) ---
      // Если узел в стеке — значит это РОДИТЕЛЬ, из которого мы вынырнули.
      IsParentNode := (Length(TailStack) > 0) and (TailStack[High(TailStack)] = CurrentID);
      if IsParentNode then
     VisualLevel := Length(TailStack) - 1
      else
        VisualLevel := Length(TailStack);
      // Защита от отрицательного уровня
      if VisualLevel < 0 then VisualLevel := 0;
      // --- ШАГ 3: ФИКСАЦИЯ И ОТРИСОВКА ---
    // Вычисляем уровень вложенности
    if (CurrentID <> FNextStartID) and (VisualLevel = 0) then VisualLevel := 1;
    //   LastLevel := i; // возможно понадобится где-то ещё
    // 1. Формируем префикс (только линии и уровень)

    {$REGION 'ЗАПЕКАНИЕ СООБЩЕНИЯ'}

     case FMode of //////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////////

      emToViewer:
        begin
               if IsParentNode then ////////////////////////////////////////////////////////////////////////
      begin

               if FIsLineExtraction and (Length(TailStack) <= FDepthCeiling) and
     (TailStack[High(TailStack)] = CurrentID) then/// участок обрыва цикла, если извлекалась линия по нажатию кнопки
      begin
        // Мы физически поднялись до потолка, где сидит родительский узел! Нить полностью извлечена.
        Break; //Мгновенный выход из цикла while!
      end;
      end;
        // Вызываем генерацию HTML function TServerWorker.RenderNodeHTML(AID, ALevel, ALastLevel: Integer; const AContent: string): string;
         // и сразу кладем в список
        HTML_Acc.Append(RenderNodeHTML(CurrentID, VisualLevel, LastLevel, FDB.GetNodeContent(CurrentID), TailStack, IsParentNode));
        LastLevel := VisualLevel;
        end;

      emToArtist:
        begin
        // Пока пусто
        end;

      emToNetwork:
        begin
          // Пока пусто
        end;

    end; // Конец case

                     // ВОТ СЮДА МЫ ПЕРЕМЕЩАЕМ ОБРЫВАНИЕ ЦИКЛА:


    {$ENDREGION}
    // --- ШАГ 4: ВСПЛЫТИЕ ---
      if IsParentNode then ////////////////////////////////////////////////////////////////////////
      begin
         SetLength(TailStack, Length(TailStack) - 1);
               if FIsLineExtraction and (Length(TailStack) <= FDepthCeiling) then/// участок обрыва цикла, если извлекалась линия по нажатию кнопки
      begin
        // Мы физически поднялись до потолка, где сидит родительский узел! Нить полностью извлечена.
        Break; //мгновенный выход из цикла while!
      end;
         Pop(CountStack); // счётчик карточек не восстанавливаем — горизонт считает все карточки чанка//!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!!
         DoLog('<<< ВСПЛЫТИЕ ИЗ ВЕТКИ (возврат в ' + IntToStr(CurrentID) + ')');
      end;

      CurrentID := NodeB;// [T1] СМЕНА ТАКТА ПРОВЕРКИ УСЛОВИЙ - ТЕКУЩИЙ УЗЕЛ РАВЕН ПРЕДШЕСТВЕННИКУ
                Inc(NodeCount);
          // 🏛️ СТАРЫЙ ЛИНЕЙНЫЙ ПРЕДОХРАНИТЕЛЬ (ГОРИЗОНТАЛЬНАЯ ПАГИНАЦИЯ КОНТЕНТА)
          // Данный узел считает общее число выведенных карточек на экран.
          // При превышении лимита FMaxNodes он жестко обрубает цикл,
          //if (FMaxNodes > 0) and (NodeCount >= FMaxNodes) then
          //        begin
          //          FSavedStack := StackToString(TailStack);
          //          FNextStartID := CurrentID;
          //          WriteLn('Запекаем >'+IntToStr(FNextStartID)+ 'стёк-'+FSavedStack+'NodeB='+IntToStr(CurrentID));
          //                                         if (FNextStartID <> 0) and (CurrentID <> 0) then
          //                      begin
          //                                    WriteLn('Запекаем в кнопку'+IntToStr(FNextStartID)+ 'стёк-'+FSavedStack+'NodeB='+IntToStr(CurrentID));
          //                        HTML_Acc.Append(RenderAjaxButton(FNextStartID, FSavedStack, FIsLineExtraction));
          //
          //                       end;
          //                          Break;
          //                        end;

          if (FMaxNodes > 0) and (NodeCount >= FMaxNodes) then
begin
  FSavedStack := StackToString(TailStack);
  FNextStartID := CurrentID;

  // Проверяем: не уперся ли следующий узел в потолок всплытия при извлечении линии?
  // Если CurrentID сидит на вершине стека (это родитель), и после всплытия из него
  // глубина стека станет меньше FDepthCeiling — значит, продолжать больше нечего!
  if FIsLineExtraction and (Length(TailStack) > 0) and
     (TailStack[High(TailStack)] = CurrentID)
     and ((Length(TailStack) - 1) < FDepthCeiling)
     then
  begin
    DoLog('[ФИНИШ НИТИ] Следующий узел ' + IntToStr(CurrentID) + ' — потолок всплытия. Кнопку не запекаем!');
  end
  else if (FNextStartID <> 0) and (CurrentID <> 0) then
  begin
    WriteLn('Запекаем в кнопку ' + IntToStr(FNextStartID) + ' стёк-' + FSavedStack + ' NodeB=' + IntToStr(CurrentID));
    HTML_Acc.Append(RenderAjaxButton(FNextStartID, FSavedStack, FIsLineExtraction, FDepthCeiling));
  end;

  Break;
end;

                     // 🛡️ СИСТЕМНЫЙ ТОРМОЗ СТАРОЙ ПАГИНАЦИИ И СТРАХОВКА ОТ ЗАЦИКЛИВАНИЯ
           // Срабатывает, когда стек полностью пуст (мы на поверхности дерева),
           // а текущая нода совпала со стартовым маркером.
           // Останавливает цикл, предотвращая уход сервера в мертвую петлю.
           if (CurrentID = FNextStartID) and (Length(TailStack) = 0) then
           begin
             FSavedStack := StackToString(TailStack);
            WriteLn('Запекаем CurrentID = FNextStartID'+IntToStr(FNextStartID)+ 'стёк-'+FSavedStack+'NodeB='+IntToStr(CurrentID));
             Break;
           end;

    end;
    {$ENDREGION} // КОНЕЦ ЦИКЛА ФОРМИРОВАНИЯ ПАКЕТА

    {$REGION'ПЕРЕДАЧА ПАКЕТА В ДОСТАВКУ'}
    case FMode of
emToViewer:

  begin
        //  2. ЗАКРЫВАЕМ СТРАНИЦУ СТРОГО ДЛЯ ГЛАВНОГО ОКНА (ЕСЛИ ЭТО НЕ ЧАНК):
        if not FChunk then
        begin
          // финальный тег закрытия страницы
          HTML_Acc.Append('</body></html>');
          //--------------------

        end else FChunk := False;

        FHtmlBuffer := HTML_Acc.ToString;
      end;

emToArtist:
        begin
        // ПОКА ПУСТО
        end;
        end;
    {$ENDREGION} // КОНЕЦ ПЕРЕДАЧИ ПАКЕТА В ДОСТАВКУ
    finally
      // БЕЗОПАСНАЯ ОЧИСТКА:
      if Assigned(HTML_Acc) then HTML_Acc.Free;
      if Assigned(StrList) then StrList.Free;
    end;

  DoLog('--- СТРУКТУРА ЗАВЕРШЕНА ---');

end;



procedure TServerWorker.Execute;
begin
  while not Terminated do
  begin
    //Sleep(1000);
  end;
end;

end.

