{ The SILK layer of Opus (RFC 6716, 4.2) read down to the symbols it codes,
  and written back from them, through poaopus's range coder (TOpCoder), so
  that a SILK-only or hybrid frame goes through the model as a CELT frame
  does. Only what is read is followed: the SILK decoder's indices and
  pulses (silk_decode_indices, silk_decode_pulses, the shell coder, the
  signs, the stereo predictor), the order silk_Decode reads them in, and
  opus_decode_frame's redundancy flags and its CELT layer from band 17 in
  a hybrid frame. No audio is made. After libopus 1.5.2 (BSD licence, see
  doc/opus-COPYING); written from its reading, not copied. }
unit poasilk;

{$mode objfpc}{$H+}

interface

uses SysUtils, poaopus;

{ True if the TOC's frames are SILK-only or hybrid. }
function OpusIsSilk(Toc: Byte): Boolean;

{ Reads (or writes) one SILK-only or hybrid frame of Len bytes of the
  packet whose TOC is Toc through C: InitDecode on the frame's bytes, or
  InitEncode with SilkEncodeRoom(Toc, Len) bytes. Gives the bytes at the
  frame's end that are a redundant CELT frame, outside the range coder (0
  if none): they go as they are. Raises EOpus on what it cannot follow. }
procedure SilkFrame(C: TOpCoder; Toc: Byte; Len: Integer; out RedBytes: Integer);

{ The room the encoder needs to write a frame of Len bytes back: libopus
  strips the zero bytes at the end of a SILK-only frame, which the decoder
  then reads as zeros, so writing it back may run past Len; the first Len
  bytes are the frame. A hybrid frame's CELT layer needs its exact size. }
function SilkEncodeRoom(Toc: Byte; Len: Integer): Integer;

{ True if the frame Data[0..Len-1] is read to its end and written back the
  same, byte for byte (its redundant CELT bytes aside, which go as they
  are): then the model can carry it. Never raises. }
function SilkRoundTrip(const Data; Len: Integer; Toc: Byte): Boolean;

implementation

{$I poasilktab.inc}

const
  { 64 * log2(1 + x) }
  SK_LG: array[0..63] of LongInt = (
    0, 64, 101, 128, 149, 165, 180, 192, 203, 213, 221, 229, 237, 244, 250, 256,
    262, 267, 272, 277, 281, 285, 290, 293, 297, 301, 304, 308, 311, 314, 317, 320,
    323, 326, 328, 331, 333, 336, 338, 341, 343, 345, 347, 349, 351, 354, 355, 357,
    359, 361, 363, 365, 367, 368, 370, 372, 373, 375, 376, 378, 380, 381, 383, 384);

const
  TYPE_VOICED = 2;
  COND_INDEP = 0;
  COND_INDEP_NO_LTP = 1;
  COND_COND = 2;
  NLSF_QUANT_MAX_AMPLITUDE = 4;
  SHELL_LEN = 16;
  MAX_PULSES = 16;
  MAX_FRAME = 320;            { 20 ms at 16 kHz }
  MAX_BLOCKS = 20;

type
  TSilkState = record
    Frames, SubFr, FsKHz, FrameLen, Chans, Order: Integer;
    Vad: array[0..1, 0..2] of Integer;
    LbrrFlag: array[0..1] of Integer;
    Lbrr: array[0..1, 0..2] of Integer;
    PrevType: array[0..1] of Integer;
  end;

function OpusIsSilk(Toc: Byte): Boolean;
begin
  Result := (Toc shr 3) < 16;
end;

procedure Setup(var S: TSilkState; Toc: Byte);
var
  cfg, ms: Integer;
begin
  S := Default(TSilkState);
  cfg := Toc shr 3;
  if cfg < 12 then
  begin
    case cfg and 3 of 0: ms := 10; 1: ms := 20; 2: ms := 40; else ms := 60; end;
    case cfg shr 2 of 0: S.FsKHz := 8; 1: S.FsKHz := 12; else S.FsKHz := 16; end;
  end
  else
  begin
    if Odd(cfg) then ms := 20 else ms := 10;
    S.FsKHz := 16;
  end;
  if ms = 10 then begin S.Frames := 1; S.SubFr := 2; end
  else begin S.Frames := ms div 20; S.SubFr := 4; end;
  S.FrameLen := S.SubFr * 5 * S.FsKHz;
  if (Toc and 4) <> 0 then S.Chans := 2 else S.Chans := 1;
  if S.FsKHz = 16 then S.Order := 16 else S.Order := 10;
end;

function IMin2(A, B: Integer): Integer; inline;
begin if A < B then Result := A else Result := B; end;
function IMax2(A, B: Integer): Integer; inline;
begin if A > B then Result := A else Result := B; end;

{ silk_gains_dequant's step }
function NextGain(g, ix: Integer): Integer;
var
  t: Integer;
begin
  Dec(ix, 4);
  t := 2 * 36 - 64 + g;
  if ix > t then Result := g + 2 * ix - t else Result := g + ix;
  if Result < 0 then Result := 0; if Result > 63 then Result := 63;
end;

procedure Indices(C: TOpCoder; var S: TSilkState; n, frame: Integer; lbrr: Boolean;
  cond: Integer; out sig, qo: Integer);
var
  ix, i, k, cb1, per, entry: Integer;
  ecIx: array[0..15] of Integer;
  absLag, m: Boolean;
  sel, cdf: PByte;
  pg, dg, g, hi, lo, j, p1, p2, same: Integer;
begin
  { a packet of one frame: the last symbols themselves say it better }
  m := (C.Ox <> nil) and (not lbrr or (S.Frames > 1));
  C.Salt := LongWord(Ord(lbrr)) * $9E370000;
  if m and lbrr then
  begin
    { the frame it repeats, as the last packet had it }
    with C.Sk[n + 2] do begin pg := HG; dg := HDG; end;
    Move(C.SkOld[n, frame], C.Sk[n + 2], SK_IDX);
    if cond = COND_COND then with C.Sk[n + 2] do begin HG := pg; HDG := dg; end;
  end;
  with C.Sk[n + 2 * Ord(lbrr)] do
  begin
  if m then C.Ctx6(HSig, HSig * 64 + frame, HSig * 128 + IMin2(HG, 63), S.Vad[n, frame] * 8 + frame, HPer * 4 + HSig, IMin2(HSums[19] , 20));
  if lbrr or (S.Vad[n, frame] <> 0) then
    ix := C.Icdf(oeSkType, 1, n, SILK_TYPE_OFFSET_VAD_ICDF, 8) + 2
  else
    ix := C.Icdf(oeSkType, 0, n, SILK_TYPE_OFFSET_NO_VAD_ICDF, 8);
  sig := ix shr 1;
  qo := ix and 1;
  { gains }
  pg := HG; dg := HDG; g := HG;
  if cond = COND_COND then
  begin
    if m then C.Ctx6(g div 4 + 64 * sig, dg + 64 * sig, g, sig * 4 + HSig, IMin2(HSums[19], 20) * 4 + sig, 0);
    dg := C.Icdf(oeSkGainDelta, 0, sig, SILK_DELTA_GAIN_ICDF, 8);
    g := NextGain(g, dg);
  end
  else
  begin
    if m then C.Ctx6(pg * 4 + sig, pg div 4 + 64 * (sig * 4 + HSig), sig, dg * 64 + pg div 2, sig * 4 + HSig, IMin2(HSums[19], 20) * 16 + pg div 8);
    hi := C.IcdfP(oeSkGainMsb, sig, n, @SILK_GAIN_ICDF[sig * 8], 8, 8);
    if m then C.Ctx6((hi * 8 - pg + 64) * 4 + sig, (hi * 8 - pg + 64) * 16 + sig * 4 + HSig, hi, hi * 8 + sig, (hi * 8 - pg + 64) * 64 + dg, pg);
    lo := C.Icdf(oeSkGainLsb, sig, n, SILK_UNIFORM8_ICDF, 8);
    g := IMax2(hi * 8 + lo, pg - 16); if g > 63 then g := 63;
    dg := IMax2(0, IMin2(40, g - pg + 4));
  end;
  HGainAt[0] := g;
  for i := 1 to S.SubFr - 1 do
  begin
    if m then C.Ctx6(dg * 8 + i, sig * 8 + i, g div 2 + 64 * sig, dg * 64 + IMax2(0, IMin2(63, g - pg + 32)), (g - pg + 64) * 8 + i, (dg * 4 + sig) * 64 + g div 4);
    dg := C.Icdf(oeSkGainDelta, i, sig, SILK_DELTA_GAIN_ICDF, 8);
    g := NextGain(g, dg);
    HGainAt[i] := g;
  end;
  if m then begin HG := g; HDG := dg; end;
  { LSFs: the first stage, then each coefficient's residual }
  p1 := HCb1;
  if m then C.Ctx6(p1 + 64 * (sig shr 1), p1 + 64 * (sig * 4 + HSig), sig, g div 4 + 64 * sig, (HIx[0] * 16 + HIx[1]) * 4 + sig, p1 * 16 + HIx[0]);
  if S.Order = 16 then
  begin
    cb1 := C.IcdfP(oeSkNlsf1, (sig shr 1) + 2, n, @SILK_NLSF_CB1_ICDF_WB[(sig shr 1) * 32], 32, 8);
    sel := @SILK_NLSF_CB2_SELECT_WB[cb1 * 8];
    cdf := @SILK_NLSF_CB2_ICDF_WB[0];
  end
  else
  begin
    cb1 := C.IcdfP(oeSkNlsf1, sig shr 1, n, @SILK_NLSF_CB1_ICDF_NB_MB[(sig shr 1) * 32], 32, 8);
    sel := @SILK_NLSF_CB2_SELECT_NB_MB[cb1 * 5];
    cdf := @SILK_NLSF_CB2_ICDF_NB_MB[0];
  end;
  i := 0;
  while i < S.Order do
  begin
    entry := sel[i shr 1];
    ecIx[i] := ((entry shr 1) and 7) * (2 * NLSF_QUANT_MAX_AMPLITUDE + 1);
    ecIx[i + 1] := ((entry shr 5) and 7) * (2 * NLSF_QUANT_MAX_AMPLITUDE + 1);
    Inc(i, 2);
  end;
  same := Ord(cb1 = p1); p1 := 4; p2 := 4;
  for i := 0 to S.Order - 1 do
  begin
    if m then
    begin
      C.Ctx6((cb1 * 16 + i) * 2, (i * 16 + p1) * 16 + p2, ((cb1 * 16 + i) * 16 + p1) * 2, (i * 16 + HIx[i]) * 2 + same, ((i * 16 + HIx[i]) * 16 + p1) * 2 + same, ((cb1 * 16 + i) * 16 + HIx[i]) * 2 + same);
      C.Nx[0] := (HIx[i] - 4) * 64 * same; C.Nx[1] := (p1 - 4) * 64; C.Nx[2] := (HIx[i] - 4) * 64; C.Nx[3] := (p2 - 4) * 64;
    end;
    ix := C.IcdfP(oeSkNlsf2, i, Ord(S.Order = 16), cdf + ecIx[i], 2 * NLSF_QUANT_MAX_AMPLITUDE + 1, 8);
    if ix = 0 then C.Icdf(oeSkNlsfExt, i, 0, SILK_NLSF_EXT_ICDF, 8)
    else if ix = 2 * NLSF_QUANT_MAX_AMPLITUDE then C.Icdf(oeSkNlsfExt, i, 1, SILK_NLSF_EXT_ICDF, 8);
    p2 := p1; p1 := ix; if m then HIx[i] := ix;
  end;
  if m then HCb1 := cb1;
  if m then C.Ctx6(same * 4 + sig, (sig * 4 + HSig) * 2 + same, cb1, frame, 0, dg);
  if S.SubFr = 4 then C.Icdf(oeSkInterp, -1, n, SILK_NLSF_INTERPOLATION_FACTOR_ICDF, 8);
  if sig = TYPE_VOICED then
  begin
    absLag := True;
    if (cond = COND_COND) and (S.PrevType[n] = TYPE_VOICED) then
      begin
        j := C.Icdf(oeSkPitchDelta, -1, n, SILK_PITCH_DELTA_ICDF, 8);
        if j > 0 then begin absLag := False; if m then begin HLag := IMax2(16, IMin2(288, HLag + j - 9)); j := HLag - 2 * S.FsKHz; if j < 0 then j := 0; HLagHi := IMin2(31, j div (S.FsKHz shr 1)); HLagLo := j mod (S.FsKHz shr 1); end; end;
      end;
    if absLag then
    begin
      if m then C.Ctx6(HLagHi + 64 * Ord(HSig = TYPE_VOICED), S.FsKHz, HLagHi * 16 + HLagLo, Ord(HSig = TYPE_VOICED), (HLagHi * 16 + HLagLo) * 2 + Ord(HSig = TYPE_VOICED), HLagHi * 8 + HPer);
      hi := C.Icdf(oeSkPitchHigh, -1, S.FsKHz shr 2, SILK_PITCH_LAG_ICDF, 8);
      if m then C.Ctx6(IMax2(-3, IMin2(3, hi - HLagHi)) * 16 + HLagLo, (IMax2(-3, IMin2(3, hi - HLagHi)) * 16 + HLagLo) * 2 + Ord(HSig = TYPE_VOICED), hi, hi * 64 + HLagHi, 0, HLagLo);
      case S.FsKHz of
        8: lo := C.Icdf(oeSkPitchLow, -1, 0, SILK_UNIFORM4_ICDF, 8);
        12: lo := C.Icdf(oeSkPitchLow, -1, 1, SILK_UNIFORM6_ICDF, 8);
      else lo := C.Icdf(oeSkPitchLow, -1, 2, SILK_UNIFORM8_ICDF, 8);
      end;
      if m then begin HLagHi := hi; HLagLo := lo; HLag := 2 * S.FsKHz + hi * (S.FsKHz shr 1) + lo; end;
    end;
    if m then C.Ctx6(HContour, HContour * 32 + HLagHi, HLagHi, Ord(absLag) * 64 + HContour, HSig, HPer);
    if S.FsKHz = 8 then
    begin
      if S.SubFr = 4 then j := C.Icdf(oeSkContour, -1, 0, SILK_PITCH_CONTOUR_NB_ICDF, 8)
      else j := C.Icdf(oeSkContour, -1, 1, SILK_PITCH_CONTOUR_10_MS_NB_ICDF, 8);
    end
    else
    begin
      if S.SubFr = 4 then j := C.Icdf(oeSkContour, -1, 2, SILK_PITCH_CONTOUR_ICDF, 8)
      else j := C.Icdf(oeSkContour, -1, 3, SILK_PITCH_CONTOUR_10_MS_ICDF, 8);
    end;
    if m then begin HContour := j; C.Ctx6(HPer * 4 + HSig, HPer * 32 + g div 4, HContour, HLtp[3] * 4 + HPer, HLagHi, HLtp[0] * 64 + HLtp[3]); end;
    per := C.Icdf(oeSkPer, -1, n, SILK_LTP_PER_INDEX_ICDF, 8);
    p1 := HLtp[3]; p2 := HLtp[2]; if HPer <> per then begin p1 := 32 + HPer; p2 := 32 + HPer; end;
    for k := 0 to S.SubFr - 1 do
    begin
      if m then C.Ctx6(per * 4 + k, (p1 * 4 + per) * 2 + Ord(k > 0), (p1 * 64 + p2) * 4 + per, (HLtp[k] * 4 + HPer) * 4 + per, (HGainAt[k] div 4) * 4 + per, HLagHi * 4 + per);
      case per of
        0: j := C.Icdf(oeSkLtp, k, 0, SILK_LTP_GAIN_ICDF_0, 8);
        1: j := C.Icdf(oeSkLtp, k, 1, SILK_LTP_GAIN_ICDF_1, 8);
      else j := C.Icdf(oeSkLtp, k, 2, SILK_LTP_GAIN_ICDF_2, 8);
      end;
      p2 := p1; p1 := j; if m then HLtp[k] := j;
    end;
    if m then HPer := per;
    if cond = COND_INDEP then C.Icdf(oeSkLtpScale, -1, n, SILK_LTPSCALE_ICDF, 8);
  end;
  S.PrevType[n] := sig;
  if m then HSig := sig;
  C.Icdf(oeSkSeed, -1, n, SILK_UNIFORM4_ICDF, 8);
  end;
end;

{ The shell coder's split of p pulses at Q[at..at+2*h-1] into two halves of
  h, at level lev; dr: the pulses expected in the h after them. }
function Split(C: TOpCoder; var S: TSilkState; n, p, lev, idx, at, h, dr, ty: Integer; m: Boolean): Integer;
var
  t: PByte;
  i, l, a, b, lg, d: Integer;
  q: PLongInt;
  function LG8(x: Integer): Integer;
  begin
    Result := SK_LG[IMin2(x, 63)];
  end;
begin
  if p <= 0 then Exit(0);
  case lev of
    0: t := @SILK_SHELL_CODE_TABLE0[SILK_SHELL_CODE_TABLE_OFFSETS[p]];
    1: t := @SILK_SHELL_CODE_TABLE1[SILK_SHELL_CODE_TABLE_OFFSETS[p]];
    2: t := @SILK_SHELL_CODE_TABLE2[SILK_SHELL_CODE_TABLE_OFFSETS[p]];
  else t := @SILK_SHELL_CODE_TABLE3[SILK_SHELL_CODE_TABLE_OFFSETS[p]];
  end;
  if m then
  begin
    q := @C.Sk[n].HQ[320 + at];
    l := 0; for i := 1 to h do Inc(l, q[-i]);
    if h < 4 then begin l := 0; for i := 1 to 2 * h do Inc(l, q[-i] * 4 div (2 * h)); end else l := l * 4 div h;
    dr := dr * 4 div h;       { both: in 1/4 of a pulse a place }
    a := 0; b := 0;
    if ty >= 4 then begin lg := C.Sk[n].HLag; if at - lg - 1 >= -319 then
      begin
        for i := -1 to h do begin d := q[i - lg]; Inc(a, d); if (i >= 0) and (i < h) then Inc(a, d); end;
        for i := h - 1 to 2 * h do if i - lg < 0 then begin d := q[i - lg]; Inc(b, d); if (i >= h) and (i < 2 * h) then Inc(b, d); end;
      end; end;
    C.NCx := 8; C.Gx[0] := l; C.Gx[1] := dr; C.Gx[2] := a; C.Gx[3] := b; C.Gx[4] := idx; C.Gx[5] := ty; C.Gx[6] := IMin2(q[-1], 7); C.Gx[7] := IMin2(q[-2], 7);
  end;
  Result := C.IcdfP(oeSkShell, lev, idx, t, p + 1, 8);
end;

procedure Shell(C: TOpCoder; var S: TSilkState; n: Integer; var Q: array of Integer; at, p4, next, ty: Integer; m: Boolean);
var
  p3, p2, p1: array[0..7] of Integer;
  i, j, k, r3, r2, r1, z: Integer;
begin
  p3[0] := Split(C, S, n, p4, 3, 0, at, 8, next div 2, ty, m); p3[1] := p4 - p3[0];
  { the depth-first order of silk_shell_decoder: each half to its leaves }
  for i := 0 to 1 do
  begin
    if i = 0 then r3 := p3[1] else r3 := next div 2;           { in the 8 after }
    p2[2 * i] := Split(C, S, n, p3[i], 2, i, at + 8 * i, 4, r3 div 2, ty, m); p2[2 * i + 1] := p3[i] - p2[2 * i];
    for j := 0 to 1 do
    begin
      if j = 0 then r2 := p2[2 * i + 1] else r2 := r3 div 2;   { in the 4 after }
      p1[4 * i + 2 * j] := Split(C, S, n, p2[2 * i + j], 1, 2 * i + j, at + 8 * i + 4 * j, 2, r2 div 2, ty, m);
      p1[4 * i + 2 * j + 1] := p2[2 * i + j] - p1[4 * i + 2 * j];
      for k := 0 to 1 do
      begin
        if k = 0 then r1 := p1[4 * i + 2 * j + 1] else r1 := r2 div 2;
        z := at + 8 * i + 4 * j + 2 * k;
        Q[z] := Split(C, S, n, p1[4 * i + 2 * j + k], 0, 4 * i + 2 * j + k, z, 1, r1 div 2, ty, m);
        Q[z + 1] := p1[4 * i + 2 * j + k] - Q[z];
        if m then begin C.Sk[n].HQ[320 + z] := Q[z]; C.Sk[n].HQ[321 + z] := Q[z + 1]; end;
      end;
    end;
  end;
end;

procedure Pulses(C: TOpCoder; var S: TSilkState; n, sig, qo: Integer; lbrr: Boolean);
var
  rate, iter, i, j, k, p, a, ty, s1, s2, s3, g, nx: Integer;
  m: Boolean;
  sum, nls: array[0..MAX_BLOCKS - 1] of Integer;
  q: array[0..MAX_BLOCKS * SHELL_LEN - 1] of Integer;
  icdf: array[0..1] of Byte;
begin
  m := (C.Ox <> nil) and (not lbrr or (S.Frames > 1)); ty := sig * 2 + qo;
  if m then with C.Sk[n + 2 * Ord(lbrr)] do
  begin
    s1 := 0; for i := 10 to 19 do Inc(s1, HSums[i]);
    C.Ctx6(ty, ty * 64 + IMin2(s1 div 4, 63), IMin2(s1 div 8, 63), ty * 64 + HGainAt[0], ty * 64 + IMin2(63, IMax2(0, HGainAt[1] - HGainAt[0] + 32)), IMin2(HSums[19], 20));
  end;
  rate := C.IcdfP(oeSkRate, sig shr 1, 0, @SILK_RATE_LEVELS_ICDF[(sig shr 1) * 9], 9, 8);
  iter := S.FrameLen shr 4;
  if iter * SHELL_LEN < S.FrameLen then Inc(iter);
  if iter > MAX_BLOCKS then raise EOpus.Create('SILK frame length');
  for i := 0 to iter - 1 do
  begin
    nls[i] := 0;
    if m then with C.Sk[n + 2 * Ord(lbrr)] do
    begin
      { HSums[20 + i]: this frame's; before them the last frame's }
      s1 := HSums[19 + i]; s2 := HSums[18 + i]; s3 := HSums[17 + i];
      j := i * 4 div iter;
      if j > 0 then g := HGainAt[j] - HGainAt[j - 1] else g := 0;
      if i * 4 mod iter >= 4 then g := 0;
      g := IMax2(-6, IMin2(6, g)) + 6;
      C.Ctx6((rate * 8 + ty) * 32 + s1, (rate * 32 + IMin2((s1 + s2 + 1) div 2, 31)) * 64 + IMin2(s3, 31), (s1 * 32 + s2) * 8 + ty, (rate * 32 + i) * 8 + ty, (rate * 16 + g) * 32 + s1, ((s1 + s2 + s3 + HSums[16 + i] + 2) div 4 * 8 + ty) * 16 + rate);
      C.Nx[0] := (SK_LG[s1] - 128) * 2; C.Nx[1] := (SK_LG[s2] - 128) * 2; C.Nx[2] := SK_LG[(s3 + HSums[16 + i]) div 2] * 2 - 256; C.Nx[3] := (g - 6) * 64;
    end;
    sum[i] := C.IcdfP(oeSkBlock, rate, 0, @SILK_PULSES_PER_BLOCK_ICDF[rate * 18], 18, 8);
    while sum[i] = MAX_PULSES + 1 do
    begin
      Inc(nls[i]);
      if nls[i] = 10 then
        sum[i] := C.IcdfP(oeSkBlockMore, nls[i], 1, @SILK_PULSES_PER_BLOCK_ICDF[9 * 18 + 1], 17, 8)
      else
        sum[i] := C.IcdfP(oeSkBlockMore, nls[i], 0, @SILK_PULSES_PER_BLOCK_ICDF[9 * 18], 18, 8);
    end;
    if m then C.Sk[n + 2 * Ord(lbrr)].HSums[20 + i] := sum[i];
  end;
  for i := 0 to iter - 1 do
  begin
    if i + 1 < iter then nx := sum[i + 1] else nx := sum[i];
    if sum[i] > 0 then Shell(C, S, n + 2 * Ord(lbrr), q, i * SHELL_LEN, sum[i], nx, ty, m)
    else for k := 0 to SHELL_LEN - 1 do begin q[i * SHELL_LEN + k] := 0; if m then C.Sk[n + 2 * Ord(lbrr)].HQ[320 + i * SHELL_LEN + k] := 0; end;
  end;
  if m then with C.Sk[n + 2 * Ord(lbrr)] do
  begin
    { this frame ends where the next begins }
    for k := 319 downto 0 do if k >= 320 - iter * 16 then HQ[k] := HQ[k + iter * 16] else HQ[k] := 0;
    for k := 0 to 19 do if k >= 20 - iter then HSums[k] := sum[k - (20 - iter)] else HSums[k] := 0;
  end;
  for i := 0 to iter - 1 do
    if nls[i] > 0 then
    begin
      for k := 0 to SHELL_LEN - 1 do
      begin
        a := q[i * SHELL_LEN + k];
        for j := 0 to nls[i] - 1 do
          a := 2 * a + C.Icdf(oeSkLsb, j, k and 7, SILK_LSB_ICDF, 8);
        q[i * SHELL_LEN + k] := a;
      end;
      sum[i] := sum[i] or (nls[i] shl 5);
    end;
  { signs: silk_decode_signs }
  icdf[1] := 0;
  for i := 0 to ((S.FrameLen + SHELL_LEN div 2) shr 4) - 1 do
  begin
    p := sum[i];
    if p > 0 then
    begin
      if (p and $1F) < 6 then j := p and $1F else j := 6;
      icdf[0] := SILK_SIGN_ICDF[7 * (qo + 2 * sig) + j];
      for k := 0 to SHELL_LEN - 1 do
        if q[i * SHELL_LEN + k] > 0 then
          C.Icdf(oeSkSign, j, qo + 2 * sig, icdf, 8);
    end;
  end;
end;

procedure StereoPred(C: TOpCoder);
var
  n: Integer;
begin
  C.Icdf(oeSkStJoint, -1, 0, SILK_STEREO_PRED_JOINT_ICDF, 8);
  for n := 0 to 1 do
  begin
    C.Icdf(oeSkSt3, n, 0, SILK_UNIFORM3_ICDF, 8);
    C.Icdf(oeSkSt5, n, 0, SILK_UNIFORM5_ICDF, 8);
  end;
end;

{ silk_Decode for every SILK frame of one Opus frame (opus_decode_frame's
  loop), with the LBRR data read and skipped as a normal decode does. }
procedure SilkLayer(C: TOpCoder; var S: TSilkState);
var
  n, i, sym, cond, sig, qo, onlyMid, prevOnlyMid: Integer;
begin
  for n := 0 to S.Chans - 1 do
  begin
    for i := 0 to S.Frames - 1 do S.Vad[n, i] := C.BitLogp(oeSkVad, i, n, 1);
    S.LbrrFlag[n] := C.BitLogp(oeSkLbrr, -1, n, 1);
  end;
  for n := 0 to S.Chans - 1 do
  begin
    for i := 0 to 2 do S.Lbrr[n, i] := 0;
    if S.LbrrFlag[n] <> 0 then
    begin
      if S.Frames = 1 then S.Lbrr[n, 0] := 1
      else
      begin
        if S.Frames = 2 then sym := C.Icdf(oeSkLbrrFlags, 2, n, SILK_LBRR_FLAGS_2_ICDF, 8) + 1
        else sym := C.Icdf(oeSkLbrrFlags, 3, n, SILK_LBRR_FLAGS_3_ICDF, 8) + 1;
        for i := 0 to S.Frames - 1 do S.Lbrr[n, i] := (sym shr i) and 1;
      end;
    end;
  end;
  for i := 0 to S.Frames - 1 do
    for n := 0 to S.Chans - 1 do
      if S.Lbrr[n, i] <> 0 then
      begin
        if (S.Chans = 2) and (n = 0) then
        begin
          StereoPred(C);
          if S.Lbrr[1, i] = 0 then C.Icdf(oeSkMidOnly, 1, 0, SILK_STEREO_ONLY_CODE_MID_ICDF, 8);
        end;
        if (i > 0) and (S.Lbrr[n, i - 1] <> 0) then cond := COND_COND else cond := COND_INDEP;
        Indices(C, S, n, i, True, cond, sig, qo);
        Pulses(C, S, n, sig, qo, True);
        C.Salt := 0;
      end;
  prevOnlyMid := 0;
  for i := 0 to S.Frames - 1 do
  begin
    onlyMid := 0;
    if S.Chans = 2 then
    begin
      StereoPred(C);
      if S.Vad[1, i] = 0 then onlyMid := C.Icdf(oeSkMidOnly, 0, 0, SILK_STEREO_ONLY_CODE_MID_ICDF, 8);
    end;
    for n := 0 to S.Chans - 1 do
      if (n = 0) or (onlyMid = 0) then
      begin
        if i = 0 then cond := COND_INDEP
        else if (n > 0) and (prevOnlyMid <> 0) then cond := COND_INDEP_NO_LTP
        else cond := COND_COND;
        Indices(C, S, n, i, False, cond, sig, qo);
        C.Salt := 0;
        Pulses(C, S, n, sig, qo, False);
        if C.Ox <> nil then Move(C.Sk[n], C.SkOld[n, i], SizeOf(TSkHist));
      end;
    prevOnlyMid := onlyMid;
  end;
end;

function SilkEncodeRoom(Toc: Byte; Len: Integer): Integer;
begin
  if (Toc shr 3) >= 12 then Result := Len else Result := OP_MAX_FRAME;
end;

procedure SilkFrame(C: TOpCoder; Toc: Byte; Len: Integer; out RedBytes: Integer);
var
  S: TSilkState;
  hybrid: Boolean;
  cfg: Integer;
begin
  RedBytes := 0;
  Setup(S, Toc);
  C.FrameLen := Len;
  cfg := Toc shr 3;
  hybrid := cfg >= 12;
  C.LM := S.Frames - 1 + 4 * Ord(S.SubFr = 2);
  C.Chans := S.Chans;
  SilkLayer(C, S);
  if C.Tell + 17 + 20 * Ord(hybrid) <= 8 * Len then
  begin
    if (not hybrid) or (C.BitLogp(oeRedundancy, -1, 0, 12) <> 0) then
    begin
      C.BitLogp(oeCeltToSilk, -1, 0, 1);
      if hybrid then RedBytes := LongInt(C.UInt(oeRedBytes, -1, 0, 256)) + 2
      else RedBytes := Len - ((C.Tell + 7) shr 3);
      if (RedBytes > Len) or ((Len - RedBytes) * 8 < C.Tell) then
        raise EOpus.Create('redundancy does not fit');
      { the range coder ends before the redundant frame (dec.storage -=
        redundancy_bytes); no bit was read from the end yet }
      C.Storage := Len - RedBytes;
    end;
  end;
  if hybrid then
  begin
    if C.Encoding and (LongInt(C.Storage) <> Len - RedBytes) then
      raise EOpus.Create('hybrid frame room');
    if Odd(cfg) then C.LM := 3 else C.LM := 2;
    if cfg < 14 then C.EndBand := 19 else C.EndBand := 21;
    C.StartBand := 17;
    CeltFrame(C);
  end;
end;

function SilkRoundTrip(const Data; Len: Integer; Toc: Byte): Boolean;
var
  c: TOpCoder;
  tape: TOpTape;
  red, red2: Integer;
begin
  Result := False;
  if (Len <= 1) or (Len > OP_MAX_FRAME) or not OpusIsSilk(Toc) then Exit;
  c := TOpCoder.Create;
  tape := TOpTape.Create;
  try
    try
      c.Hook := tape;
      c.InitDecode(Data, Len);
      SilkFrame(c, Toc, Len, red);
      if c.Err or ((Toc shr 3 >= 12) and (c.Tell > 8 * LongInt(c.Storage))) then Exit;
      c.InitEncode(SilkEncodeRoom(Toc, Len));
      SilkFrame(c, Toc, Len, red2);
      c.Done;
      Result := (not c.Err) and (tape.Pos = tape.Cnt) and (red2 = red) and
                CompareMem(@c.Buf[0], @Data, Len - red);
    except
      Result := False;
    end;
  finally
    tape.Free;
    c.Free;
  end;
end;

end.
