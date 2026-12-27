{ poaside's runs of one byte (CodeRun, poa_side_run) against a byte at a
  time, and its tables' few counters in use (ByteMap, HistMap) against the
  tables whole: the same stream, the same models after it, and the same
  outcome for a damaged one.
    test_runs [rounds] [seed] }
program test_runs;

{$I ../poa.inc}

uses SysUtils, poacm, poaside;

type
  TParts = array of TBytes;

var
  Seed: LongWord;
  Bits: Integer = 12;
  Fails: Integer = 0;

{$push}{$Q-}{$R-}
function Rnd(n: LongWord): LongWord;
begin
  Seed := Seed * 1664525 + 1013904223;
  Result := (Seed shr 8) mod n;
end;

function Sum(var h: QWord; p: PByte; n: SizeInt): QWord;
var i: SizeInt;
begin
  for i := 0 to n - 1 do h := (h xor p[i]) * QWord($100000001B3);
  Result := h;
end;
{$pop}

{ packets of runs of every length, of few values (so that a run meets an
  older one), and what is between them }
function Make: TParts;
var
  k, i, len, kind: Integer;
  b: Byte;
  d: TBytes;
begin
  Result := nil;
  SetLength(Result, 1 + Rnd(5));
  for k := 0 to High(Result) do
  begin
    d := nil;
    for i := 0 to Rnd(8) do
    begin
      kind := Rnd(6);
      case Rnd(4) of
        0: len := Rnd(100);
        1: len := Rnd(2000);
        2: len := 4000 + Rnd(300);
        else len := Rnd(40000);
      end;
      if kind = 5 then len := len mod 300;
      b := Byte(Rnd(256));
      if kind < 3 then b := Byte(255 * Rnd(2));
      SetLength(d, Length(d) + len);
      if len = 0 then Continue;
      FillChar(d[Length(d) - len], len, b);
      if kind = 5 then
        for len := Length(d) - len to High(d) do d[len] := Byte(Rnd(256))
      else if Rnd(3) = 0 then d[High(d) - Integer(Rnd(len))] := Byte(Rnd(256));
    end;
    Result[k] := d;
  end;
end;

function State(m: TSideModels): QWord;
var i, n: SizeInt; t: array of LongWord;
begin
  Result := QWord($CBF29CE484222325);
  { the four tables, one after the other }
  n := SizeInt(1) shl m.ByteBits;
  t := nil;
  SetLength(t, 4 * n);
  FillDWord(t[0], Length(t), 32768);
  for i := 0 to High(m.ByteMap) do
    if m.ByteMap[i].Key <> 0 then t[m.ByteMap[i].Key - 1] := m.ByteMap[i].V;
  if m.ByteT[0].S <> nil then
    for i := 0 to 3 do Move(m.ByteT[i].S[0], t[i * n], n * 4);
  Sum(Result, @t[0], Length(t) * 4);
  Sum(Result, @m.ByteMx.W[0], Length(m.ByteMx.W) * SizeOf(m.ByteMx.W[0]));
  Sum(Result, @m.MatchT.S[0], Length(m.MatchT.S) * SizeOf(m.MatchT.S[0]));
  Sum(Result, @m.HistLen, SizeOf(m.HistLen));
  if m.HistLen > 0 then Sum(Result, @m.Hist[0], m.HistLen);
  t := nil;
  SetLength(t, SizeInt(1) shl HIST_HASH_BITS);
  for i := 0 to High(m.HistMap) do
    if m.HistMap[i].Key <> 0 then t[m.HistMap[i].Key - 1] := m.HistMap[i].V;
  if m.HistHash <> nil then Move(m.HistHash[0], t[0], Length(t) * 4);
  Sum(Result, @t[0], Length(t) * 4);
end;

function Encode(const p: TParts; slow: Boolean; out st: QWord): TBytes;
var m: TSideModels; ac: TArith; k: Integer; d: TBytes;
begin
  NoRuns := slow;
  NoMaps := slow;
  m := TSideModels.Create(Bits);
  try
    ac.InitEncode;
    for k := 0 to High(p) do
    begin
      d := Copy(p[k]);
      m.CodeBytes(ac, d, Length(d), k mod 3);
    end;
    Result := ac.Finish;
    st := State(m);
  finally
    m.Free;
  end;
end;

{ what comes out, or the error, as one number }
function Decode(const c: TBytes; const p: TParts; slow: Boolean; out same: Boolean; out st: QWord): QWord;
var m: TSideModels; ac: TArith; k: Integer; d: TBytes;
begin
  NoRuns := slow;
  NoMaps := slow;
  same := True;
  st := 0;
  Result := QWord($CBF29CE484222325);
  m := TSideModels.Create(Bits);
  try
    try
      ac.InitDecode(c, 0);
      for k := 0 to High(p) do
      begin
        d := nil;
        m.CodeBytes(ac, d, Length(p[k]), k mod 3);
        if Length(d) > 0 then
        begin
          Sum(Result, @d[0], Length(d));
          if CompareByte(d[0], p[k][0], Length(d)) <> 0 then same := False;
        end;
      end;
      st := State(m);
    except
      on EPoaFormat do begin Result := 1; same := False; end;
    end;
  finally
    m.Free;
  end;
end;

procedure Check(ok: Boolean; const what: string; r: Integer);
begin
  if ok then Exit;
  Inc(Fails);
  WriteLn('FAIL: ', what, ', round ', r);
end;

var
  r, rounds, k, damaged: Integer;
  p: TParts;
  a, b, h: TBytes;
  s1, s2, t1, t2: QWord;
  ok1, ok2: Boolean;
begin
  rounds := StrToIntDef(ParamStr(1), 60);
  Seed := LongWord(StrToIntDef(ParamStr(2), 1));
  damaged := 0;
  for r := 1 to rounds do
  begin
    { of 2^12, the tables are whole from the start }
    Bits := 12 + 6 * (r and 1);
    p := Make;
    a := Encode(p, False, s1);
    b := Encode(p, True, s2);
    Check((Length(a) = Length(b)) and (CompareByte(a[0], b[0], Length(a)) = 0), 'the streams differ', r);
    Check(s1 = s2, 'the models differ after encoding', r);
    t1 := Decode(b, p, False, ok1, s1);
    t2 := Decode(b, p, True, ok2, s2);
    Check(ok1 and ok2 and (t1 = t2), 'not the bytes that went in', r);
    Check(s1 = s2, 'the models differ after decoding', r);
    for k := 1 to 2 do
    begin
      h := Copy(b);
      if Rnd(3) = 0 then SetLength(h, Rnd(Length(h)) + 1);
      h[Rnd(Length(h))] := Byte(Rnd(256));
      t1 := Decode(h, p, False, ok1, s1);
      t2 := Decode(h, p, True, ok2, s2);
      Check((t1 = t2) and (s1 = s2), 'a damaged stream, another outcome', r);
      Inc(damaged);
    end;
  end;
  WriteLn(rounds, ' rounds of runs, ', damaged, ' damaged streams: ', Fails, ' differences');
  if Fails > 0 then Halt(1);
end.
