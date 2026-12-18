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

procedure Indices(C: TOpCoder; var S: TSilkState; n, frame: Integer; lbrr: Boolean;
  cond: Integer; out sig, qo: Integer);
var
  ix, i, k, cb1, per, entry: Integer;
  ecIx: array[0..15] of Integer;
  absLag: Boolean;
  sel, cdf: PByte;
begin
  if lbrr or (S.Vad[n, frame] <> 0) then
    ix := C.Icdf(oeSkType, 1, n, SILK_TYPE_OFFSET_VAD_ICDF, 8) + 2
  else
    ix := C.Icdf(oeSkType, 0, n, SILK_TYPE_OFFSET_NO_VAD_ICDF, 8);
  sig := ix shr 1;
  qo := ix and 1;
  { gains }
  if cond = COND_COND then
    C.Icdf(oeSkGainDelta, 0, sig, SILK_DELTA_GAIN_ICDF, 8)
  else
  begin
    C.IcdfP(oeSkGainMsb, sig, n, @SILK_GAIN_ICDF[sig * 8], 8, 8);
    C.Icdf(oeSkGainLsb, sig, n, SILK_UNIFORM8_ICDF, 8);
  end;
  for i := 1 to S.SubFr - 1 do
    C.Icdf(oeSkGainDelta, i, sig, SILK_DELTA_GAIN_ICDF, 8);
  { LSFs: the first stage, then each coefficient's residual }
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
  for i := 0 to S.Order - 1 do
  begin
    ix := C.IcdfP(oeSkNlsf2, i, Ord(S.Order = 16), cdf + ecIx[i], 2 * NLSF_QUANT_MAX_AMPLITUDE + 1, 8);
    if ix = 0 then C.Icdf(oeSkNlsfExt, i, 0, SILK_NLSF_EXT_ICDF, 8)
    else if ix = 2 * NLSF_QUANT_MAX_AMPLITUDE then C.Icdf(oeSkNlsfExt, i, 1, SILK_NLSF_EXT_ICDF, 8);
  end;
  if S.SubFr = 4 then C.Icdf(oeSkInterp, -1, n, SILK_NLSF_INTERPOLATION_FACTOR_ICDF, 8);
  if sig = TYPE_VOICED then
  begin
    absLag := True;
    if (cond = COND_COND) and (S.PrevType[n] = TYPE_VOICED) then
      if C.Icdf(oeSkPitchDelta, -1, n, SILK_PITCH_DELTA_ICDF, 8) > 0 then absLag := False;
    if absLag then
    begin
      C.Icdf(oeSkPitchHigh, -1, S.FsKHz shr 2, SILK_PITCH_LAG_ICDF, 8);
      case S.FsKHz of
        8: C.Icdf(oeSkPitchLow, -1, 0, SILK_UNIFORM4_ICDF, 8);
        12: C.Icdf(oeSkPitchLow, -1, 1, SILK_UNIFORM6_ICDF, 8);
      else C.Icdf(oeSkPitchLow, -1, 2, SILK_UNIFORM8_ICDF, 8);
      end;
    end;
    if S.FsKHz = 8 then
    begin
      if S.SubFr = 4 then C.Icdf(oeSkContour, -1, 0, SILK_PITCH_CONTOUR_NB_ICDF, 8)
      else C.Icdf(oeSkContour, -1, 1, SILK_PITCH_CONTOUR_10_MS_NB_ICDF, 8);
    end
    else
    begin
      if S.SubFr = 4 then C.Icdf(oeSkContour, -1, 2, SILK_PITCH_CONTOUR_ICDF, 8)
      else C.Icdf(oeSkContour, -1, 3, SILK_PITCH_CONTOUR_10_MS_ICDF, 8);
    end;
    per := C.Icdf(oeSkPer, -1, n, SILK_LTP_PER_INDEX_ICDF, 8);
    for k := 0 to S.SubFr - 1 do
      case per of
        0: C.Icdf(oeSkLtp, k, 0, SILK_LTP_GAIN_ICDF_0, 8);
        1: C.Icdf(oeSkLtp, k, 1, SILK_LTP_GAIN_ICDF_1, 8);
      else C.Icdf(oeSkLtp, k, 2, SILK_LTP_GAIN_ICDF_2, 8);
      end;
    if cond = COND_INDEP then C.Icdf(oeSkLtpScale, -1, n, SILK_LTPSCALE_ICDF, 8);
  end;
  S.PrevType[n] := sig;
  C.Icdf(oeSkSeed, -1, n, SILK_UNIFORM4_ICDF, 8);
end;

{ The shell coder's split of p pulses into two halves, at level lev. }
function Split(C: TOpCoder; p, lev, idx: Integer): Integer;
var
  t: PByte;
begin
  if p <= 0 then Exit(0);
  case lev of
    0: t := @SILK_SHELL_CODE_TABLE0[SILK_SHELL_CODE_TABLE_OFFSETS[p]];
    1: t := @SILK_SHELL_CODE_TABLE1[SILK_SHELL_CODE_TABLE_OFFSETS[p]];
    2: t := @SILK_SHELL_CODE_TABLE2[SILK_SHELL_CODE_TABLE_OFFSETS[p]];
  else t := @SILK_SHELL_CODE_TABLE3[SILK_SHELL_CODE_TABLE_OFFSETS[p]];
  end;
  Result := C.IcdfP(oeSkShell, lev, idx, t, p + 1, 8);
end;

procedure Shell(C: TOpCoder; var Q: array of Integer; at, p4: Integer);
var
  p3, p2, p1: array[0..7] of Integer;
  i, j, k: Integer;
begin
  p3[0] := Split(C, p4, 3, 0); p3[1] := p4 - p3[0];
  { the depth-first order of silk_shell_decoder: each half to its leaves }
  for i := 0 to 1 do
  begin
    p2[2 * i] := Split(C, p3[i], 2, i); p2[2 * i + 1] := p3[i] - p2[2 * i];
    for j := 0 to 1 do
    begin
      p1[4 * i + 2 * j] := Split(C, p2[2 * i + j], 1, 2 * i + j);
      p1[4 * i + 2 * j + 1] := p2[2 * i + j] - p1[4 * i + 2 * j];
      for k := 0 to 1 do
      begin
        Q[at + 8 * i + 4 * j + 2 * k] := Split(C, p1[4 * i + 2 * j + k], 0, 4 * i + 2 * j + k);
        Q[at + 8 * i + 4 * j + 2 * k + 1] := p1[4 * i + 2 * j + k] - Q[at + 8 * i + 4 * j + 2 * k];
      end;
    end;
  end;
end;

procedure Pulses(C: TOpCoder; var S: TSilkState; sig, qo: Integer);
var
  rate, iter, i, j, k, p, a: Integer;
  sum, nls: array[0..MAX_BLOCKS - 1] of Integer;
  q: array[0..MAX_BLOCKS * SHELL_LEN - 1] of Integer;
  icdf: array[0..1] of Byte;
begin
  rate := C.IcdfP(oeSkRate, sig shr 1, 0, @SILK_RATE_LEVELS_ICDF[(sig shr 1) * 9], 9, 8);
  iter := S.FrameLen shr 4;
  if iter * SHELL_LEN < S.FrameLen then Inc(iter);
  if iter > MAX_BLOCKS then raise EOpus.Create('SILK frame length');
  for i := 0 to iter - 1 do
  begin
    nls[i] := 0;
    sum[i] := C.IcdfP(oeSkBlock, rate, 0, @SILK_PULSES_PER_BLOCK_ICDF[rate * 18], 18, 8);
    while sum[i] = MAX_PULSES + 1 do
    begin
      Inc(nls[i]);
      if nls[i] = 10 then
        sum[i] := C.IcdfP(oeSkBlockMore, nls[i], 1, @SILK_PULSES_PER_BLOCK_ICDF[9 * 18 + 1], 17, 8)
      else
        sum[i] := C.IcdfP(oeSkBlockMore, nls[i], 0, @SILK_PULSES_PER_BLOCK_ICDF[9 * 18], 18, 8);
    end;
  end;
  for i := 0 to iter - 1 do
    if sum[i] > 0 then Shell(C, q, i * SHELL_LEN, sum[i])
    else for k := 0 to SHELL_LEN - 1 do q[i * SHELL_LEN + k] := 0;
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
        Pulses(C, S, sig, qo);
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
        Pulses(C, S, sig, qo);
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
