{ What a FLAC residual should be, from the residuals before it (format 4).

  FLAC's encoder fits a predictor to each block, and what it leaves, the
  residual, still holds what that predictor could not reach: a longer
  past, how the last block's predictor missed. A cascade of two adaptive
  filters (sign-sign LMS over the last 32 residuals, then over the last
  16 of what the first one misses) and, for the second channel of a
  stereo frame, a small filter over the first channel's residuals around
  the same sample (all of the first channel is coded before the second)
  predict it; the model codes the residual less that prediction.

  A filter state for each signal a subframe can hold: left, right, side
  and mid in a stereo frame, each channel otherwise. Its weights start at
  zero (the prediction is FLAC's) and the prediction is used only while,
  over the last few hundred residuals of that signal, it made them
  shorter. Integers only: the same on every platform. }
unit poaflpred;

{$I poa.inc}
{$ifdef POA_FAST}
  {$R-}{$Q-}
{$endif}

interface

uses poaflac, poacm;

const
  FP_N1 = 32;                    { the first filter's order }
  FP_SH1 = 12;                   { its weights' fraction bits }
  FP_N2 = 16;
  FP_SH2 = 11;
  FP_SH3 = 10;                   { the stereo filter's }
  FP_STEP3 = 4;
  FP_EMA = 256;                  { the running means' length }
  FP_LIM = Int64(1) shl 40;      { every value kept is clamped to this }
  FP_WLIM = 1 shl 24;            { and every weight to this }
  FP_PLIM = 1 shl 20;            { and every filter's prediction to this }
  FP_MAXBLOCK = 65536;
  FL5_LONG = 256;                { format 5's long filter }
  FL5_BUF = 4096;

type
  { a sign-sign LMS filter over 16-bit inputs; poacore.c's FpFilter (the
    same layout) does its work }
  TFpFilter = record
    N, Sh: Integer;
    W: array[0..FP_N1 - 1] of LongInt;
    X: array[0..FP_N1 - 1] of LongInt;   { X[0] the newest }
    A: array[0..FP_N1 - 1] of LongInt;   { each input's step, signed }
    Avg: LongInt;
    procedure Init(AN, ASh: Integer);
    function Predict: LongInt;
    procedure Update(Err, V: LongInt);
  end;

  { poacore.c's FpState, the same layout }
  TFpState = record
    F1, F2: TFpFilter;
    P1, P2, P3: LongInt;         { the filters' predictions for this residual }
    W3, X3: array[0..2] of LongInt;
    Pad: LongInt;
    LenR, LenD: Int64;           { running means of the residuals' bit length, and of what is coded (x1024) }
    E: Int64;                    { the prediction }
  end;

  PFpState = ^TFpState;

  { format 5: a filter over the last 256 of what the cascade leaves, one
    for each signal too; poacore.c's FlLong, the same layout, all of its
    work there }
  TFlLong = record
    LR, LD, MR, MD: Int64;
    At, Avg, P, Ready: LongInt;
    W: array[0..FL5_LONG - 1] of SmallInt;
    X, S: array[0..FL5_BUF + FL5_LONG - 1] of SmallInt;
  end;
  PFlLong = ^TFlLong;

  TFlPred = class
  public
    constructor Create;
    { every field, after it is coded }
    procedure Field(C: TFlCoder; El: TFlElem; Ctx: Integer; V: Int64);
    { before a residual is coded: what to take from it (0: nothing) }
    function Expect(C: TFlCoder): Int64;
    { after: the residual }
    procedure Residual(C: TFlCoder; R: Int64);
    { for poacore.c's poa_fl_res, which does the two whole }
    procedure Hand(out S: PFpState; out R: PLongInt; out AChan, ANChan, ABs: LongInt);
    { for poa_fl5_res: this signal's long filter }
    function LongFilter: PFlLong;
  private
    Lf: array[0..11] of array of TFlLong;   { made when first asked for }
    NChan, Assign, Bs, Ch, Kind: Integer;
    St: array[0..11] of TFpState;
    R0: array of LongInt;        { channel 0's residuals in this frame, 0 where it has none }
    function KindOf(C: Integer): Integer;
  end;

implementation

{ poacore.c's (poacm links it), on a TFpFilter }
function poa_fp_predict(var f: TFpFilter): LongInt; cdecl; external;
procedure poa_fp_update(var f: TFpFilter; err, v: LongInt); cdecl; external;

function Clamp(V: Int64): Int64; inline;
begin
  if V > FP_LIM then Result := FP_LIM
  else if V < -FP_LIM then Result := -FP_LIM
  else Result := V;
end;

function Sat16(V: Int64): LongInt; inline;
begin
  if V > 32767 then Result := 32767
  else if V < -32767 then Result := -32767
  else Result := LongInt(V);
end;

function BitLen(V: QWord): Integer; inline;
begin
  Result := 0;
  while V <> 0 do begin Inc(Result); V := V shr 1; end;
end;

function ClampW(V: LongInt): LongInt; inline;
begin
  if V > FP_WLIM then Result := FP_WLIM
  else if V < -FP_WLIM then Result := -FP_WLIM
  else Result := V;
end;

function ClampP(V: Int64): LongInt; inline;
begin
  if V > FP_PLIM then Result := FP_PLIM
  else if V < -FP_PLIM then Result := -FP_PLIM
  else Result := LongInt(V);
end;

function Sign(V: LongInt): LongInt; inline;
begin
  if V > 0 then Result := 1 else if V < 0 then Result := -1 else Result := 0;
end;

{ ---- the filter ---- }

procedure TFpFilter.Init(AN, ASh: Integer);
begin
  N := AN; Sh := ASh;
  FillChar(W, SizeOf(W), 0);
  FillChar(X, SizeOf(X), 0);
  FillChar(A, SizeOf(A), 0);
  Avg := 0;
end;

{ the dot product, rounded, clamped to FP_PLIM }
function TFpFilter.Predict: LongInt;
begin
  Result := poa_fp_predict(Self);
end;

{ the weights a step toward the error's sign (each clamped to FP_WLIM),
  then V in, with its step: larger for an input large against the recent
  ones (8, 16 or 32, by the running mean of their magnitude); the steps
  of the second and the ninth input halve as they pass }
procedure TFpFilter.Update(Err, V: LongInt);
begin
  poa_fp_update(Self, Err, V);
end;

{ ---- the residuals ---- }

constructor TFlPred.Create;
var
  i: Integer;
begin
  inherited Create;
  SetLength(R0, FP_MAXBLOCK + 2);
  for i := 0 to High(St) do
  begin
    FillChar(St[i], SizeOf(St[i]), 0);
    St[i].F1.Init(FP_N1, FP_SH1);
    St[i].F2.Init(FP_N2, FP_SH2);
  end;
end;

{ The filter state for channel C of this frame: by what the subframe holds
  (0 left, 1 right, 2 side, 3 mid) in a stereo frame, by channel if not. }
function TFlPred.KindOf(C: Integer): Integer;
begin
  if NChan = 2 then
    case Assign of
      8: if C = 0 then Result := 0 else Result := 2;
      9: if C = 0 then Result := 2 else Result := 1;
      10: if C = 0 then Result := 3 else Result := 2;
    else Result := C;
    end
  else Result := 4 + (C and 7);
end;

procedure TFlPred.Field(C: TFlCoder; El: TFlElem; Ctx: Integer; V: Int64);
var
  i, n: Integer;
begin
  if (El <> feSubType) or (Ctx <> 1) then Exit;
  { a subframe starts }
  if C.Chan = 0 then
  begin
    NChan := C.NChan; Assign := C.Assign;
    Bs := C.BlockSize;
    if Bs > FP_MAXBLOCK then Bs := FP_MAXBLOCK;
    { channel 0's residuals: none before its predictor's order, none at
      all in a constant or verbatim subframe }
    if (V >= 8) and (V <= 12) then n := V - 8
    else if V >= 32 then n := V - 31
    else n := Bs;
    if n > Bs then n := Bs;
    for i := 0 to n - 1 do R0[i] := 0;
  end;
  Ch := C.Chan and 7;
  Kind := KindOf(Ch);
end;

procedure TFlPred.Hand(out S: PFpState; out R: PLongInt; out AChan, ANChan, ABs: LongInt);
begin
  S := @St[Kind]; R := @R0[0];
  AChan := Ch; ANChan := NChan; ABs := Bs;
end;

function TFlPred.LongFilter: PFlLong;
begin
  if Lf[Kind] = nil then
  begin
    SetLength(Lf[Kind], 1);
    FillChar(Lf[Kind][0], SizeOf(TFlLong), 0);
  end;
  Result := @Lf[Kind][0];
end;

function TFlPred.Expect(C: TFlCoder): Int64;
var
  n: Integer;
  sp: ^TFpState;
begin
  sp := @St[Kind];
  n := C.ResIdx;
  sp^.P1 := sp^.F1.Predict;
  sp^.P2 := sp^.F2.Predict;
  sp^.P3 := 0;
  if (Ch = 1) and (NChan = 2) and (n < Bs) then
  begin
    if n > 0 then sp^.X3[0] := R0[n - 1] else sp^.X3[0] := 0;
    sp^.X3[1] := R0[n];
    if n + 1 < Bs then sp^.X3[2] := R0[n + 1] else sp^.X3[2] := 0;
    sp^.P3 := ClampP(SarInt64(Int64(sp^.W3[0]) * sp^.X3[0] + Int64(sp^.W3[1]) * sp^.X3[1] +
      Int64(sp^.W3[2]) * sp^.X3[2] + (1 shl (FP_SH3 - 1)), FP_SH3));
  end;
  sp^.E := Int64(sp^.P1) + sp^.P2 + sp^.P3;
  if sp^.LenD > sp^.LenR then Result := 0 else Result := sp^.E;
end;

procedure TFlPred.Residual(C: TFlCoder; R: Int64);
var
  i, n: Integer;
  r16, e: LongInt;
  sp: ^TFpState;
begin
  sp := @St[Kind];
  n := C.ResIdx;
  R := Clamp(R);
  r16 := Sat16(R);
  if (Ch = 0) and (n < Bs) then R0[n] := r16;
  sp^.LenR := sp^.LenR + (Int64(BitLen(QWord(Abs(R)))) * 1024 - sp^.LenR) div FP_EMA;
  sp^.LenD := sp^.LenD + (Int64(BitLen(QWord(Abs(Clamp(R - sp^.E))))) * 1024 - sp^.LenD) div FP_EMA;
  if (Ch = 1) and (NChan = 2) then
  begin
    e := r16 - sp^.P1 - sp^.P2 - sp^.P3;
    for i := 0 to 2 do
      if e > 0 then sp^.W3[i] := ClampW(sp^.W3[i] + FP_STEP3 * Sign(sp^.X3[i]))
      else if e < 0 then sp^.W3[i] := ClampW(sp^.W3[i] - FP_STEP3 * Sign(sp^.X3[i]));
  end;
  e := r16 - sp^.P1;
  sp^.F2.Update(e - sp^.P2, e);
  sp^.F1.Update(r16 - sp^.P1, r16);
end;

end.
