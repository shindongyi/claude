/* ==========================================================================
   판매미신고 마이그 — 판매(정정)신고서 SR_Sales_H / SR_Sales_D
   --------------------------------------------------------------------------
   [요구사항 — 고객 정정 (12/8 오픈)]
   대상   : 본점 / 온라인 포함
            판매취소가 확정되지 않은 모든 교환권 (빌상태·상품위치 조건 없음)
            단, 5KM C(인도장운송)·N(재보세운송)·Q(국제우편) 운송신고(G1)가 한 번이라도 있었던 건 제외
                현장인도 교환권 제외
            상품 + GWP 모두 포함
   우선순위 : 1 DLI E 인도장 운송신고가 있는 교환권
              2 출국일 20261208 / 3 20261209 / 4 20261210 / 5 그 외
   인천   : 마이그 아님. 전일 21시~당일 6시 매출을 배치로 돌리면 12/1 일자로 나가는지 확인 → 전용 배치

   [금액 — 판매신고(SA0107M/D) 적재 쿼리와 동일]
            실단가 = 순매출 / (수량 × 입수),  순매출 = 실판매금액 - (오프라인 + 온라인 결제할인)
            미화·원화 모두 FN_IF_CSTM_DMPT_CAL(…, 2, 'T'),  GWP 는 별도 블록에서 0
            물품구분 = 환급여부(REFU_OBRK_YN), 제조구분 = 상품구분 + 브랜드 기업규모, 정상/할인 = 할인금액

   [구조 — 통물(step2) 최종 쿼리와 같은 형태]
   0) 대상 교환권 TT_SALE_BILL 먼저 만들기 (SA0100M FULL 1번 + 제외조건 여기서 다 처리)
   1) TEMP DDL (TMP_SALES_H / TMP_SALES_D)
   2) 조회 쿼리 : TT_SALE_BILL × (SA0103D 상품 / SA0109D GWP) → 마스터 조인 → Header+Detail 컬럼 한 줄
   3) PL/SQL   : 2) 쿼리를 커서로 → 교환권 바뀔 때 채번(FN_MA_AUTO_NO 'MA76') + Header, 모든 행 Detail
   4) 검증
   5) 본테이블 적재

   신고번호 : FN_MA_AUTO_NO( 회사코드, 'MA76', 세관||과||보세구역||YY||'C', 등록자ID )
              ※ 함수가 내부에서 COMMIT → DRY RUN 이 완전한 ROLLBACK 이 안 됨 (개발기에서 테스트)
   ========================================================================== */


/* ==========================================================================
   0) 대상 교환권 TT_SALE_BILL
      - 날짜는 리터럴 (CTAS 에 바인드변수 X)  기준일 20261207 / 신고일 20261208
      - 운송신고 : BO0110M(보세운송) × BO0110D(빌) × IFWM11M(EDI)  EDI_DOC_CLS_CD + CSTM_RPT_CLS_CD
      - 현장인도 : BO031(고객인도구분 0 인도예정 / 1 고객인도 / 2 미인도)에는 없음 → 원천 확인 중
        SELECT * FROM MA0151D WHERE COMP_CD = '01' AND COMM_CTG_DTL_NM LIKE '%현장%';
        SELECT TABLE_NAME, COLUMN_NAME, COMMENTS FROM ALL_COL_COMMENTS WHERE OWNER = 'US_OWNER' AND COMMENTS LIKE '%현장%';
   ========================================================================== */
-- DROP TABLE TT_SALE_BILL PURGE;
CREATE TABLE TT_SALE_BILL AS
WITH
BOND AS (
    SELECT '05' AS STOR_CD, '본점'   AS STOR_NM, '01022006' AS BOND_GRN_CD FROM DUAL UNION ALL
    SELECT '06' AS STOR_CD, '온라인(본점)' AS STOR_NM, '01022006' AS BOND_GRN_CD FROM DUAL     -- ★ 온라인 포함 ※ 온라인 점코드·보세구역 확인
--  UNION ALL
--  SELECT '15' AS STOR_CD, 'T1-DF4' AS STOR_NM, '04021040' AS BOND_GRN_CD FROM DUAL UNION ALL   -- 인천 : 마이그 대상 아님 (전용 배치)
--  SELECT '17' AS STOR_CD, 'T2-DF4' AS STOR_NM, '04021041' AS BOND_GRN_CD FROM DUAL
)
SELECT /*+ FULL(A) PARALLEL(A 4) */
       A.COMP_CD
     , A.STOR_CD
     , B.STOR_NM
     , A.SALE_DT
     , A.POS_NO
     , A.RCPT_NO
     , A.BILL_NO
     , A.BILL_PROC_CLS_CD
     , A.GOOS_LOC_CLS_CD
     , A.STOC_CORN_CD
     , BL.ISSU_CORN_CD                                                   -- 출고코너
     , BL.BCA_RCEP_DT                                                    -- 인도장접수일자 (검토용)
     , BL.DELV_EDI_RPT_YN                                                -- 인도EDI신고여부 (검토용)
     , A.SYSM_TM
     , A.NATI_CD
     , A.CUST_NM
     , A.PSPT_NO
     , A.BIRT_DT
     , A.DPAT_DT
     , A.OPEN_NM
     , A.SALE_CRS_CLS_CD
     , A.NET_SELL_DOLR_AMT
     , B.BOND_GRN_CD
     , BL.CUST_DELV_CLS_CD                                               -- 고객인도구분 (검토용)
     , CASE WHEN EXISTS (SELECT 1                                        -- ★ 1 : DLI E 인도장 운송신고 있는 교환권
                           FROM BO0110M BM
                              , BO0110D BD
                              , IFWM11M IM
                          WHERE BM.COMP_CD           = BD.COMP_CD
                            AND BM.STOR_CD           = BD.STOR_CD
                            AND BM.BOND_TRAN_MNGE_NO = BD.BOND_TRAN_MNGE_NO
                            AND BM.COMP_CD           = IM.COMP_CD
                            AND BM.EDI_RPT_NO        = IM.EDI_RPT_NO
                            AND IM.EDI_DOC_CLS_CD    = 'DLI'
                            AND IM.CSTM_RPT_CLS_CD   = 'E'
                            AND BD.COMP_CD           = A.COMP_CD
                            AND BD.STOR_CD           = A.STOR_CD
                            AND BD.BILL_NO           = A.BILL_NO)    THEN 1
            WHEN A.DPAT_DT = '20261208'                                   THEN 2
            WHEN A.DPAT_DT = '20261209'                                   THEN 3
            WHEN A.DPAT_DT = '20261210'                                   THEN 4
            ELSE 5 END AS PRIORITY
  FROM SA0100M A
     , BO0101L BL
     , BOND B
 WHERE A.COMP_CD          = BL.COMP_CD
   AND A.STOR_CD          = BL.STOR_CD
   AND A.BILL_NO          = BL.BILL_NO
   AND A.COMP_CD          = '01'
   AND A.STOR_CD          = B.STOR_CD                                  -- 점 → 보세구역 (BOND 에 있는 점만)
   AND A.SALE_TYPE_CD     = '1'
   AND A.SALE_DT         <= '20261207'                                   -- ※ 기준일 (오픈 전날)
-- AND A.BILL_PROC_CLS_CD IN ('01', '02')                                -- (뺌) 빌상태 조건 없음
-- AND A.GOOS_LOC_CLS_CD  IN ('01', '02', '11', '12')                    -- (뺌) 상품위치 조건 없음
-- AND NVL(BL.DELV_EDI_RPT_YN, 'N') = 'N'                                -- (뺌) 운송신고 조건으로 대체
   AND NVL(BL.PUR_CNCL_YN, 'N') = 'N'                                    -- 구매취소 아닌 것
-- AND <현장인도 조건>                                                  -- ★ 현장인도 제외 ※ BO031 에 없음 → 원천 컬럼·코드 확인 후 넣기
   -- 판매취소 아닌 것
   AND NOT EXISTS (SELECT 1
                     FROM SA0100M E
                    WHERE E.COMP_CD       = A.COMP_CD
                      AND E.STOR_CD       = A.STOR_CD
                      AND E.BILL_NO       = A.BILL_NO
                      AND E.SALE_TYPE_CD != A.SALE_TYPE_CD
                      AND E.SALE_DT      <= '20261207')
   -- ★ 5KM C(인도장운송)·N(재보세운송)·Q(국제우편) 운송신고(G1) 한 번이라도 있었던 건 제외
   AND NOT EXISTS (SELECT 1
                     FROM BO0110M BM
                        , BO0110D BD
                        , IFWM11M IM
                    WHERE BM.COMP_CD           = BD.COMP_CD
                      AND BM.STOR_CD           = BD.STOR_CD
                      AND BM.BOND_TRAN_MNGE_NO = BD.BOND_TRAN_MNGE_NO
                      AND BM.COMP_CD           = IM.COMP_CD
                      AND BM.EDI_RPT_NO        = IM.EDI_RPT_NO
                      AND IM.EDI_DOC_CLS_CD    = '5KM'
                      AND IM.CSTM_RPT_CLS_CD  IN ('C', 'N', 'Q')
                      AND IM.EDI_DOC_STAT_CD   = 'G1'
                      AND BD.COMP_CD           = A.COMP_CD
                      AND BD.STOR_CD           = A.STOR_CD
                      AND BD.BILL_NO           = A.BILL_NO);

CREATE INDEX TT_SALE_BILL_IX1 ON TT_SALE_BILL (COMP_CD, STOR_CD, SALE_DT, POS_NO, RCPT_NO);

-- 건수 확인 (점 × 우선순위 × 빌상태 × 상품위치 × 출고코너)
SELECT STOR_NM
     , PRIORITY
     , BILL_PROC_CLS_CD
     , GOOS_LOC_CLS_CD
     , ISSU_CORN_CD
     , COUNT(*) AS BILL_CNT
  FROM TT_SALE_BILL
 GROUP BY STOR_NM, PRIORITY, BILL_PROC_CLS_CD, GOOS_LOC_CLS_CD, ISSU_CORN_CD
 ORDER BY 1, 2, 3, 4, 5;


/* ==========================================================================
   1) TEMP DDL
   ========================================================================== */
CREATE TABLE TMP_SALES_H
(
      DECLARATION_NO           VARCHAR2(27)
    , WH_CODE                  VARCHAR2(8)
    , DOC_TYPE                 VARCHAR2(3)
    , DECLARATION_DATE         VARCHAR2(8)
    , AMEND_TYPE               VARCHAR2(3)
    , DECLARATION_TYPE         VARCHAR2(1)
    , STATUS                   VARCHAR2(2)
    , C_DATETIME               DATE
    , SALE_DATE                VARCHAR2(14)
    , ITEM_AMEND_TYPE          VARCHAR2(1)
    , DELIVERY_METHOD          VARCHAR2(1)
    , DOMESTIC_TYPE            VARCHAR2(1)
    , BUYER_NAME               VARCHAR2(200)
    , NATIONALITY              VARCHAR2(10)
    , EXCHANGE_NO              VARCHAR2(30)
    , PERSONAL_TYPE            VARCHAR2(1)
    , PERSONAL_VALUE           VARCHAR2(200)
    , BIRTH_DATE               VARCHAR2(8)
    , DEPARTURE_ARRIVE_TYPE    VARCHAR2(1)
    , DEPARTURE_ARRIVE_DATE    VARCHAR2(8)
    , FLIGHT_NO                VARCHAR2(30)
    , EXCHANGE_RATE            NUMBER
    , ELECTRONIC_COMMERCE_YN   VARCHAR2(1)
    , CARRYOUT_LOC             VARCHAR2(8)
    , NO_PREFIX                VARCHAR2(20)              -- 채번 접두
    -- 참고 (Detail 연결키 + 검토용)
    , REF_COMP_CD              VARCHAR2(2)
    , REF_STOR_CD              VARCHAR2(10)
    , REF_SALE_DT              VARCHAR2(8)
    , REF_POS_NO               VARCHAR2(10)
    , REF_RCPT_NO              NUMBER
    , REF_PRIORITY             NUMBER(1)
    , REF_BILL_STAT            VARCHAR2(2)
    , REF_GOOS_LOC             VARCHAR2(2)
    , REF_NATI_CD              VARCHAR2(10)
    , REF_NET_USD              NUMBER
);

CREATE TABLE TMP_SALES_D
(
      DECLARATION_NO           VARCHAR2(27)
    , WH_CODE                  VARCHAR2(8)
    , DOC_TYPE                 VARCHAR2(3)
    , DOC_SEQ                  NUMBER
    , RAMEND_TYPE              VARCHAR2(2)
    , ITEM_TYPE                VARCHAR2(1)
    , HS_CODE                  VARCHAR2(20)
    , ITEM_CODE                VARCHAR2(30)
    , ITEM_NAME                VARCHAR2(500)
    , ITEM_NORM                VARCHAR2(100)
    , ITEM_QTY                 NUMBER
    , ITEM_COST                NUMBER
    , ITEM_AMOUNT              NUMBER
    , MAKE_TYPE                VARCHAR2(1)
    , EVENT_TYPE_CODE          VARCHAR2(1)
    , ITEM_COST_KRW            NUMBER
    , NORM_UNIT_PRICE_USD      NUMBER
    , NORM_UNIT_PRICE_KRW      NUMBER
    , CAPACITY                 VARCHAR2(50)
    , BRAND_CODE               VARCHAR2(30)
    , BRAND_NAME               VARCHAR2(300)
    , UNIT_CODE                VARCHAR2(10)
    , GWP_PRODUCT_GRADE        VARCHAR2(10)
    , GWP_LINK_ITEM_CODE       VARCHAR2(30)
    , QTY_UNIT_CODE            VARCHAR2(10)
    -- 참고
    , REF_EXCHANGE_NO          VARCHAR2(30)
    , REF_GOOS_GWP             VARCHAR2(10)
    , REF_GOOS_CD              VARCHAR2(30)
);




/* ==========================================================================
   2) 조회 쿼리 — 먼저 이것만 돌려서 결과 확인 (Header+Detail 한 줄 = 품목 1건)
      ※ MATCH_BY = 'NO_MA9301C' 는 세관상품코드 미매핑 → 상품코드로 대체됨, 확인
      ※ 상품은 MA0040C·MA0030C INNER, GWP 는 WM0310C INNER → 마스터 없는 라인 빠짐 (4-5 로 확인)
   ========================================================================== */
WITH
TONG AS (
    SELECT '960' AS CORN_CD, '04077090' AS SHED_CD FROM DUAL UNION ALL -- 제2 통합물류센터 외산
    SELECT '961' AS CORN_CD, '04077090' AS SHED_CD FROM DUAL UNION ALL -- 제2 통합물류센터 국산
    SELECT '964' AS CORN_CD, '04077137' AS SHED_CD FROM DUAL UNION ALL -- 은산 통합물류센터 외산
    SELECT '965' AS CORN_CD, '04077137' AS SHED_CD FROM DUAL UNION ALL -- 은산 통합물류센터 국산
    SELECT '968' AS CORN_CD, '04077137' AS SHED_CD FROM DUAL UNION ALL -- 은산 통합물류센터 올드 외산
    SELECT '969' AS CORN_CD, '04077137' AS SHED_CD FROM DUAL           -- 은산 통합물류센터올드 국산
)
,
-- 기준환율 (매출일별 마지막 고시)
EXCH AS (
    SELECT X.SALE_STD_DT
         , MAX(X.TRD_STD_EXCH_RTE) KEEP (DENSE_RANK LAST ORDER BY X.EXCH_RTE_NOTI_DT) AS TRD_STD_EXCH_RTE
      FROM MA0140I X
     WHERE X.COMP_CD = '01'
       AND X.CUR_CD  = 'USD'
       AND X.SALE_STD_DT IN (SELECT DISTINCT SALE_DT FROM TT_SALE_BILL)
     GROUP BY X.SALE_STD_DT
)
,
-- ① 상품 라인 (판매취소 아닌 라인)
G_LINE AS (
    SELECT A.COMP_CD
         , A.STOR_CD
         , A.BILL_NO
         , C.SEQ
         , C.GOOS_CD
         , C.AGIG_CD
         , C.GOOS_QTY AS QTY
         , C.NET_SELL_DOLR_AMT
         , C.NET_SELL_WON_AMT
         , C.SALE_DOLR_UCST
         , C.SALE_WON_UCST
         , C.DC_EVT_CD_1
         , C.OFLN_SETT_DC_DOLR_AMT                                   -- ★ 오프라인 결제할인(미화)
         , C.ONLN_SETT_DC_DOLR_AMT                                   -- ★ 온라인 결제할인(미화)
         , C.OFLN_SETT_DC_WON_AMT                                    -- ★ 오프라인 결제할인(원화)
         , C.ONLN_SETT_DC_WON_AMT                                    -- ★ 온라인 결제할인(원화)
         , C.TOT_SALE_DOLR_AMT                                       -- ★ 총매출(정상단가-미화)
         , C.TOT_SALE_WON_AMT                                        -- ★ 총매출(정상단가-원화)
         , C.DC_DOLR_AMT                                             -- ★ 할인금액(미화) → 정상/할인 구분
         , C.REFU_OBRK_YN                                            -- ★ 환급여부 → 물품구분
      FROM TT_SALE_BILL A
         , SA0103D C
     WHERE A.COMP_CD = C.COMP_CD
       AND A.STOR_CD = C.STOR_CD
       AND A.SALE_DT = C.SALE_DT
       AND A.POS_NO  = C.POS_NO
       AND A.RCPT_NO = C.RCPT_NO
       AND NVL(C.SALE_CNCL_YN, 'N') = 'N'
)
,
-- ② GWP 라인
W_LINE AS (
    SELECT A.COMP_CD
         , A.STOR_CD
         , A.BILL_NO
         , G.SEQ
         , G.GOOS_CD
         , G.PMNT_QTY AS QTY
      FROM TT_SALE_BILL A
         , SA0109D G
     WHERE A.COMP_CD = G.COMP_CD
       AND A.STOR_CD = G.STOR_CD
       AND A.SALE_DT = G.SALE_DT
       AND A.POS_NO  = G.POS_NO
       AND A.RCPT_NO = G.RCPT_NO
)
,
-- ③ 상품 환급코드 먼저 판정
CODED AS (
    SELECT C.*
         , CASE WHEN C.REFU_OBRK_YN = 'Y' THEN 'W'                                  -- ★ 판매신고(SA0107D) 와 동일
                WHEN C.REFU_OBRK_YN = 'N' AND G.GOOS_TYPE_CD = '2' THEN 'D'
                ELSE 'T' END AS CSTM_GOODS_TYPE_CD
      FROM G_LINE C
      JOIN MA0040C G
        ON G.COMP_CD = '01'
       AND G.GOOS_CD = C.GOOS_CD
)
,
-- ④ 세관상품코드 (MA9301C) — 판매 라인은 빠지면 안 되므로 LEFT
CODED2 AS (
    SELECT T.*
         , NVL(R.CSTM_GOOS_CD, T.GOOS_CD) AS NEW_CSTM_GOOS_CD
         , CASE WHEN R.CSTM_GOOS_CD IS NOT NULL THEN 'MA9301C'
                ELSE 'NO_MA9301C' END AS MATCH_BY
      FROM CODED T
      LEFT JOIN MA9301C R
        ON R.COMP_CD            = '01'
       AND R.USE_YN             = 'Y'
       AND R.EDI_RPT_YN         = 'Y'
       AND R.GOOS_CD            = T.GOOS_CD
       AND R.CSTM_GOODS_TYPE_CD = T.CSTM_GOODS_TYPE_CD
)
,
-- ⑤ Detail 항목 : 상품 + GWP
DTL AS (
    -- 상품
    SELECT 'G' AS GBN
         , A.COMP_CD
         , A.STOR_CD
         , A.BILL_NO
         , A.SEQ
         , A.GOOS_CD
         , A.MATCH_BY
         , A.CSTM_GOODS_TYPE_CD AS ITEM_TYPE
         , M.HS_CD AS HS_CODE
         , A.NEW_CSTM_GOOS_CD AS ITEM_CODE
         , B.BRAN_NM || ' ' || M.REF_NO || ' ' || M.GOOS_NM AS ITEM_NAME
         , ABS(A.QTY) AS ITEM_QTY
           -- ★ 금액 : 판매신고(SA0107D) 쿼리와 동일. 순매출 = 실판매금액 - (오프라인 + 온라인 결제할인)
         , CASE WHEN NVL(A.QTY, 0) * NVL(M.UNIT_OBTE_QTY, 1) = 0 THEN 0
                ELSE US_OWNER.FN_IF_CSTM_DMPT_CAL((ABS(A.NET_SELL_DOLR_AMT) - (ABS(NVL(A.OFLN_SETT_DC_DOLR_AMT, 0)) + ABS(NVL(A.ONLN_SETT_DC_DOLR_AMT, 0))))
                                                / (ABS(A.QTY) * NVL(M.UNIT_OBTE_QTY, 1)), 2, 'T')
           END AS ITEM_COST                                                          -- 실단가(미화) = 순매출 / (수량 × 입수)
         , US_OWNER.FN_IF_CSTM_DMPT_CAL(ABS(A.NET_SELL_DOLR_AMT) - (ABS(NVL(A.OFLN_SETT_DC_DOLR_AMT, 0)) + ABS(NVL(A.ONLN_SETT_DC_DOLR_AMT, 0))), 2, 'T') AS ITEM_AMOUNT   -- 순매출(미화)
         , CASE WHEN M.GOOS_TYPE_CD = '1' THEN 'B'
                ELSE (CASE WHEN B.ENTE_SCAL_CLS_CD = '01' THEN 'C'
                           ELSE 'D'
                      END)
           END AS MAKE_TYPE                                                          -- ★ SA0107D 동일
         , CASE WHEN NVL(A.DC_DOLR_AMT, 0) = 0 THEN '1'
                ELSE '2' END AS EVENT_TYPE_CODE                                      -- ★ 할인금액으로 판단 (SA0107D 동일)
         , CASE WHEN NVL(A.QTY, 0) * NVL(M.UNIT_OBTE_QTY, 1) = 0 THEN 0
                ELSE US_OWNER.FN_IF_CSTM_DMPT_CAL((ABS(A.NET_SELL_WON_AMT) - (ABS(NVL(A.OFLN_SETT_DC_WON_AMT, 0)) + ABS(NVL(A.ONLN_SETT_DC_WON_AMT, 0))))
                                                / (ABS(A.QTY) * NVL(M.UNIT_OBTE_QTY, 1)), 2, 'T')
           END AS ITEM_COST_KRW                                                      -- 실단가(원화)
         , US_OWNER.FN_IF_CSTM_DMPT_CAL(ABS(A.TOT_SALE_DOLR_AMT) - (ABS(NVL(A.OFLN_SETT_DC_DOLR_AMT, 0)) + ABS(NVL(A.ONLN_SETT_DC_DOLR_AMT, 0))), 2, 'T') AS NORM_UNIT_PRICE_USD   -- 정상(미화) = 총매출 - 결제할인  ※ 수량 나누기 여부 확인
         , US_OWNER.FN_IF_CSTM_DMPT_CAL(ABS(A.TOT_SALE_WON_AMT) - (ABS(NVL(A.OFLN_SETT_DC_WON_AMT, 0)) + ABS(NVL(A.ONLN_SETT_DC_WON_AMT, 0))), 2, 'T') AS NORM_UNIT_PRICE_KRW   -- 정상(원화)
         , CASE WHEN M.CSTM_GOOS_CTG_CD IN ('02', '05') AND M.GOOS_LGRP_CD <> '390' THEN V.GOOS_CAPA || ''   /* 고체형수 제외한 향수/주류 */
                WHEN M.CSTM_GOOS_CTG_CD = '02' AND M.GOOS_LGRP_CD = '390' THEN V.GOOS_CAPA || ''            /* 고체 향수 */
                WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD = '348' THEN V.GOOS_CAPA || ''            /* 담배류 액상 */
                WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD <> '348' THEN V.GOOS_CAPA || ''           /* 액상담배를 제외한 나머지 담배 */
                ELSE ''
           END AS CAPACITY
         , M.BRAN_CD AS BRAND_CODE
         , B.BRAN_NM AS BRAND_NAME
         , CASE WHEN M.CSTM_GOOS_CTG_CD IN ('02', '05') AND M.GOOS_LGRP_CD <> '390' THEN 'ML'
                WHEN M.CSTM_GOOS_CTG_CD = '02' AND M.GOOS_LGRP_CD = '390' THEN 'GR'
                WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD = '348' THEN 'ML'
                WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD <> '348' THEN 'U'
                ELSE ''
           END AS UNIT_CODE
         , '' AS GWP_PRODUCT_GRADE
         , '' AS GWP_LINK_ITEM_CODE
         , CASE WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD <> '348' THEN '갑'  /* 액상담배를 제외한 나머지 담배 */
                ELSE 'EA' END AS QTY_UNIT_CODE
      FROM CODED2 A
      JOIN MA0040C M
        ON M.COMP_CD = '01'
       AND M.GOOS_CD = A.GOOS_CD
      JOIN MA0030C B
        ON B.COMP_CD = M.COMP_CD
       AND B.BRAN_CD = M.BRAN_CD
      LEFT JOIN MA3118I V
        ON V.COMP_CD = '01'
       AND V.GOOS_CD = A.GOOS_CD
    UNION ALL
    -- GWP (물품구분 D, 금액 0)
    SELECT 'W' AS GBN
         , A.COMP_CD
         , A.STOR_CD
         , A.BILL_NO
         , A.SEQ
         , A.GOOS_CD
         , 'GWP' AS MATCH_BY
         , 'D' AS ITEM_TYPE
         , WP.HS_CD AS HS_CODE
         , A.GOOS_CD AS ITEM_CODE
         , WP.CSTM_GOOS_NM AS ITEM_NAME
         , A.QTY AS ITEM_QTY
         , 0 AS ITEM_COST
         , 0 AS ITEM_AMOUNT
         , '' AS MAKE_TYPE
         , '1' AS EVENT_TYPE_CODE
         , 0 AS ITEM_COST_KRW
         , 0 AS NORM_UNIT_PRICE_USD
         , 0 AS NORM_UNIT_PRICE_KRW
         , WP.GOOS_CAPA || '' AS CAPACITY
         , WM.BRAN_CD AS BRAND_CODE
         , WB.BRAN_NM AS BRAND_NAME
         , WP.SIZE_UNIT_CD AS UNIT_CODE
         , WI.MNGE_LVL_CD AS GWP_PRODUCT_GRADE
         , '' AS GWP_LINK_ITEM_CODE
         , 'EA' AS QTY_UNIT_CODE
      FROM W_LINE A
      JOIN WM0310C WM
        ON WM.COMP_CD = '01'
       AND WM.GOOS_CD = A.GOOS_CD
      LEFT JOIN MA0030C WB
        ON WB.COMP_CD = WM.COMP_CD
       AND WB.BRAN_CD = WM.BRAN_CD
      LEFT JOIN WM0314C WP
        ON WP.COMP_CD = '01'
       AND WP.GOOS_CD = A.GOOS_CD
      LEFT JOIN WM0310I WI
        ON WI.COMP_CD = '01'
       AND WI.GOOS_CD = A.GOOS_CD
)
SELECT
       -- Header
       H.COMP_CD
     , H.STOR_CD
     , H.SALE_DT
     , H.POS_NO
     , H.RCPT_NO
     , H.BILL_NO
     , H.STOR_NM
     , H.BOND_GRN_CD AS WH_CODE
     , 'E' AS DECL_TYPE
     , H.SALE_DT || NVL(RPAD(H.SYSM_TM, 6, '0'), '000000') AS SALE_DATE
     , 'E' AS DELIV_METHOD
     , CASE WHEN H.NATI_CD = 'KOR' THEN '1' ELSE '2' END AS DOMESTIC_TYPE
     , H.CUST_NM AS BUYER_NAME                                                       -- ※ 복호화 함수
     , NA.COMM_PROP_CONT_1 AS NATIONALITY
     , CASE WHEN H.PSPT_NO IS NOT NULL THEN '1' END AS PERSONAL_TYPE
     , H.PSPT_NO AS PERSONAL_VALUE                                                   -- ※ 복호화 함수
     , H.BIRT_DT
     , H.DPAT_DT
     , H.OPEN_NM
     , ROUND(NVL(X.TRD_STD_EXCH_RTE, 0), 2) AS EXCHANGE_RATE
     , CASE WHEN H.SALE_CRS_CLS_CD = 'OFF' THEN 'N' ELSE 'Y' END AS ELECTRONIC_COMMERCE_YN
     , CASE WHEN H.GOOS_LOC_CLS_CD IN ('02', '12') THEN T.SHED_CD END AS CARRYOUT_LOC
     , N.COMM_PROP_CONT_1 || N.COMM_PROP_CONT_2 || H.BOND_GRN_CD
       || TO_CHAR(SYSDATE, 'YY') || 'C' AS NO_PREFIX
     , H.PRIORITY
     , H.BILL_PROC_CLS_CD
     , H.GOOS_LOC_CLS_CD
     , H.NATI_CD
     , H.NET_SELL_DOLR_AMT
       -- Detail
     , D.GBN
     , D.SEQ
     , D.GOOS_CD
     , D.MATCH_BY
     , D.ITEM_TYPE
     , D.HS_CODE
     , D.ITEM_CODE
     , D.ITEM_NAME
     , US_OWNER.FN_IF_CSTM_STDZ_CONT(D.ITEM_CODE) AS ITEM_NORM            -- 규격 : 세관상품코드 기준 (SA0107D 동일)
     , D.ITEM_QTY
     , D.ITEM_COST
     , D.ITEM_AMOUNT
     , D.MAKE_TYPE
     , D.EVENT_TYPE_CODE
     , D.ITEM_COST_KRW
     , D.NORM_UNIT_PRICE_USD
     , D.NORM_UNIT_PRICE_KRW
     , D.CAPACITY
     , D.BRAND_CODE
     , D.BRAND_NAME
     , D.UNIT_CODE
     , D.GWP_PRODUCT_GRADE
     , D.GWP_LINK_ITEM_CODE
     , D.QTY_UNIT_CODE
  FROM TT_SALE_BILL H
  JOIN DTL D
    ON D.COMP_CD = H.COMP_CD
   AND D.STOR_CD = H.STOR_CD
   AND D.BILL_NO = H.BILL_NO
  LEFT JOIN MA0151D N
    ON N.COMP_CD = '01'
   AND N.WRK_MDUL_CD = 'MA'
   AND N.COMM_CTG_CD = 'MA041'
   AND N.COMM_CTG_DTL_CD = H.BOND_GRN_CD
  LEFT JOIN MA0151D NA
    ON NA.COMP_CD = '01'
   AND NA.WRK_MDUL_CD = 'MA'
   AND NA.COMM_CTG_CD = 'MA024'
   AND NA.COMM_CTG_DTL_CD = H.NATI_CD
  LEFT JOIN TONG T
    ON T.CORN_CD = NVL(H.ISSU_CORN_CD, H.STOC_CORN_CD)                             -- 출고코너 우선, 없으면 재고코너
  LEFT JOIN EXCH X
    ON X.SALE_STD_DT = H.SALE_DT
 ORDER BY H.PRIORITY, H.DPAT_DT, H.SALE_DT, H.BILL_NO, D.GBN, D.SEQ
;


/* ==========================================================================
   3) PL/SQL 적재 + 채번 — 2) 조회 쿼리를 그대로 커서로
      교환권이 바뀌는 행 : 채번 1번 + Header 1건 / 모든 행 : Detail (DOC_SEQ 1, 2, 3 …)
   ========================================================================== */
DECLARE
    V_DRY_RUN     VARCHAR2(1)  := 'Y';            -- Y: 끝나고 ROLLBACK (채번분 제외) / N: 반영
    V_REGR_ID     VARCHAR2(10) := 'MIG';          -- 채번 등록자 (확인)
    V_DECL_DT     VARCHAR2(8)  := '20261208';     -- 신고일자 (Header 4번) = 오픈일

    V_DECL_NO     VARCHAR2(27);
    V_PREV_BILL   VARCHAR2(60);
    V_SEQ         NUMBER := 0;
    V_H_CNT       NUMBER := 0;
    V_D_CNT       NUMBER := 0;
    V_EXIST       NUMBER;
    V_CUR_BILL    VARCHAR2(30);

    CURSOR C_SRC IS
    WITH
    TONG AS (
        SELECT '960' AS CORN_CD, '04077090' AS SHED_CD FROM DUAL UNION ALL -- 제2 통합물류센터 외산
        SELECT '961' AS CORN_CD, '04077090' AS SHED_CD FROM DUAL UNION ALL -- 제2 통합물류센터 국산
        SELECT '964' AS CORN_CD, '04077137' AS SHED_CD FROM DUAL UNION ALL -- 은산 통합물류센터 외산
        SELECT '965' AS CORN_CD, '04077137' AS SHED_CD FROM DUAL UNION ALL -- 은산 통합물류센터 국산
        SELECT '968' AS CORN_CD, '04077137' AS SHED_CD FROM DUAL UNION ALL -- 은산 통합물류센터 올드 외산
        SELECT '969' AS CORN_CD, '04077137' AS SHED_CD FROM DUAL           -- 은산 통합물류센터올드 국산
    )
    ,
    -- 기준환율 (매출일별 마지막 고시)
    EXCH AS (
        SELECT X.SALE_STD_DT
             , MAX(X.TRD_STD_EXCH_RTE) KEEP (DENSE_RANK LAST ORDER BY X.EXCH_RTE_NOTI_DT) AS TRD_STD_EXCH_RTE
          FROM MA0140I X
         WHERE X.COMP_CD = '01'
           AND X.CUR_CD  = 'USD'
           AND X.SALE_STD_DT IN (SELECT DISTINCT SALE_DT FROM TT_SALE_BILL)
         GROUP BY X.SALE_STD_DT
    )
    ,
    -- ① 상품 라인 (판매취소 아닌 라인)
    G_LINE AS (
        SELECT A.COMP_CD
             , A.STOR_CD
             , A.BILL_NO
             , C.SEQ
             , C.GOOS_CD
             , C.AGIG_CD
             , C.GOOS_QTY AS QTY
             , C.NET_SELL_DOLR_AMT
             , C.NET_SELL_WON_AMT
             , C.SALE_DOLR_UCST
             , C.SALE_WON_UCST
             , C.DC_EVT_CD_1
             , C.OFLN_SETT_DC_DOLR_AMT                                   -- ★ 오프라인 결제할인(미화)
             , C.ONLN_SETT_DC_DOLR_AMT                                   -- ★ 온라인 결제할인(미화)
             , C.OFLN_SETT_DC_WON_AMT                                    -- ★ 오프라인 결제할인(원화)
             , C.ONLN_SETT_DC_WON_AMT                                    -- ★ 온라인 결제할인(원화)
             , C.TOT_SALE_DOLR_AMT                                       -- ★ 총매출(정상단가-미화)
             , C.TOT_SALE_WON_AMT                                        -- ★ 총매출(정상단가-원화)
             , C.DC_DOLR_AMT                                             -- ★ 할인금액(미화) → 정상/할인 구분
             , C.REFU_OBRK_YN                                            -- ★ 환급여부 → 물품구분
          FROM TT_SALE_BILL A
             , SA0103D C
         WHERE A.COMP_CD = C.COMP_CD
           AND A.STOR_CD = C.STOR_CD
           AND A.SALE_DT = C.SALE_DT
           AND A.POS_NO  = C.POS_NO
           AND A.RCPT_NO = C.RCPT_NO
           AND NVL(C.SALE_CNCL_YN, 'N') = 'N'
    )
    ,
    -- ② GWP 라인
    W_LINE AS (
        SELECT A.COMP_CD
             , A.STOR_CD
             , A.BILL_NO
             , G.SEQ
             , G.GOOS_CD
             , G.PMNT_QTY AS QTY
          FROM TT_SALE_BILL A
             , SA0109D G
         WHERE A.COMP_CD = G.COMP_CD
           AND A.STOR_CD = G.STOR_CD
           AND A.SALE_DT = G.SALE_DT
           AND A.POS_NO  = G.POS_NO
           AND A.RCPT_NO = G.RCPT_NO
    )
    ,
    -- ③ 상품 환급코드 먼저 판정
    CODED AS (
        SELECT C.*
             , CASE WHEN C.REFU_OBRK_YN = 'Y' THEN 'W'                                  -- ★ 판매신고(SA0107D) 와 동일
                    WHEN C.REFU_OBRK_YN = 'N' AND G.GOOS_TYPE_CD = '2' THEN 'D'
                    ELSE 'T' END AS CSTM_GOODS_TYPE_CD
          FROM G_LINE C
          JOIN MA0040C G
            ON G.COMP_CD = '01'
           AND G.GOOS_CD = C.GOOS_CD
    )
    ,
    -- ④ 세관상품코드 (MA9301C) — 판매 라인은 빠지면 안 되므로 LEFT
    CODED2 AS (
        SELECT T.*
             , NVL(R.CSTM_GOOS_CD, T.GOOS_CD) AS NEW_CSTM_GOOS_CD
             , CASE WHEN R.CSTM_GOOS_CD IS NOT NULL THEN 'MA9301C'
                    ELSE 'NO_MA9301C' END AS MATCH_BY
          FROM CODED T
          LEFT JOIN MA9301C R
            ON R.COMP_CD            = '01'
           AND R.USE_YN             = 'Y'
           AND R.EDI_RPT_YN         = 'Y'
           AND R.GOOS_CD            = T.GOOS_CD
           AND R.CSTM_GOODS_TYPE_CD = T.CSTM_GOODS_TYPE_CD
    )
    ,
    -- ⑤ Detail 항목 : 상품 + GWP
    DTL AS (
        -- 상품
        SELECT 'G' AS GBN
             , A.COMP_CD
             , A.STOR_CD
             , A.BILL_NO
             , A.SEQ
             , A.GOOS_CD
             , A.MATCH_BY
             , A.CSTM_GOODS_TYPE_CD AS ITEM_TYPE
             , M.HS_CD AS HS_CODE
             , A.NEW_CSTM_GOOS_CD AS ITEM_CODE
             , B.BRAN_NM || ' ' || M.REF_NO || ' ' || M.GOOS_NM AS ITEM_NAME
             , ABS(A.QTY) AS ITEM_QTY
               -- ★ 금액 : 판매신고(SA0107D) 쿼리와 동일. 순매출 = 실판매금액 - (오프라인 + 온라인 결제할인)
             , CASE WHEN NVL(A.QTY, 0) * NVL(M.UNIT_OBTE_QTY, 1) = 0 THEN 0
                    ELSE US_OWNER.FN_IF_CSTM_DMPT_CAL((ABS(A.NET_SELL_DOLR_AMT) - (ABS(NVL(A.OFLN_SETT_DC_DOLR_AMT, 0)) + ABS(NVL(A.ONLN_SETT_DC_DOLR_AMT, 0))))
                                                    / (ABS(A.QTY) * NVL(M.UNIT_OBTE_QTY, 1)), 2, 'T')
               END AS ITEM_COST                                                          -- 실단가(미화) = 순매출 / (수량 × 입수)
             , US_OWNER.FN_IF_CSTM_DMPT_CAL(ABS(A.NET_SELL_DOLR_AMT) - (ABS(NVL(A.OFLN_SETT_DC_DOLR_AMT, 0)) + ABS(NVL(A.ONLN_SETT_DC_DOLR_AMT, 0))), 2, 'T') AS ITEM_AMOUNT   -- 순매출(미화)
             , CASE WHEN M.GOOS_TYPE_CD = '1' THEN 'B'
                    ELSE (CASE WHEN B.ENTE_SCAL_CLS_CD = '01' THEN 'C'
                               ELSE 'D'
                          END)
               END AS MAKE_TYPE                                                          -- ★ SA0107D 동일
             , CASE WHEN NVL(A.DC_DOLR_AMT, 0) = 0 THEN '1'
                    ELSE '2' END AS EVENT_TYPE_CODE                                      -- ★ 할인금액으로 판단 (SA0107D 동일)
             , CASE WHEN NVL(A.QTY, 0) * NVL(M.UNIT_OBTE_QTY, 1) = 0 THEN 0
                    ELSE US_OWNER.FN_IF_CSTM_DMPT_CAL((ABS(A.NET_SELL_WON_AMT) - (ABS(NVL(A.OFLN_SETT_DC_WON_AMT, 0)) + ABS(NVL(A.ONLN_SETT_DC_WON_AMT, 0))))
                                                    / (ABS(A.QTY) * NVL(M.UNIT_OBTE_QTY, 1)), 2, 'T')
               END AS ITEM_COST_KRW                                                      -- 실단가(원화)
             , US_OWNER.FN_IF_CSTM_DMPT_CAL(ABS(A.TOT_SALE_DOLR_AMT) - (ABS(NVL(A.OFLN_SETT_DC_DOLR_AMT, 0)) + ABS(NVL(A.ONLN_SETT_DC_DOLR_AMT, 0))), 2, 'T') AS NORM_UNIT_PRICE_USD   -- 정상(미화) = 총매출 - 결제할인  ※ 수량 나누기 여부 확인
             , US_OWNER.FN_IF_CSTM_DMPT_CAL(ABS(A.TOT_SALE_WON_AMT) - (ABS(NVL(A.OFLN_SETT_DC_WON_AMT, 0)) + ABS(NVL(A.ONLN_SETT_DC_WON_AMT, 0))), 2, 'T') AS NORM_UNIT_PRICE_KRW   -- 정상(원화)
             , CASE WHEN M.CSTM_GOOS_CTG_CD IN ('02', '05') AND M.GOOS_LGRP_CD <> '390' THEN V.GOOS_CAPA || ''   /* 고체형수 제외한 향수/주류 */
                    WHEN M.CSTM_GOOS_CTG_CD = '02' AND M.GOOS_LGRP_CD = '390' THEN V.GOOS_CAPA || ''            /* 고체 향수 */
                    WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD = '348' THEN V.GOOS_CAPA || ''            /* 담배류 액상 */
                    WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD <> '348' THEN V.GOOS_CAPA || ''           /* 액상담배를 제외한 나머지 담배 */
                    ELSE ''
               END AS CAPACITY
             , M.BRAN_CD AS BRAND_CODE
             , B.BRAN_NM AS BRAND_NAME
             , CASE WHEN M.CSTM_GOOS_CTG_CD IN ('02', '05') AND M.GOOS_LGRP_CD <> '390' THEN 'ML'
                    WHEN M.CSTM_GOOS_CTG_CD = '02' AND M.GOOS_LGRP_CD = '390' THEN 'GR'
                    WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD = '348' THEN 'ML'
                    WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD <> '348' THEN 'U'
                    ELSE ''
               END AS UNIT_CODE
             , '' AS GWP_PRODUCT_GRADE
             , '' AS GWP_LINK_ITEM_CODE
             , CASE WHEN M.CSTM_GOOS_CTG_CD = '06' AND M.GOOS_LGRP_CD <> '348' THEN '갑'  /* 액상담배를 제외한 나머지 담배 */
                    ELSE 'EA' END AS QTY_UNIT_CODE
          FROM CODED2 A
          JOIN MA0040C M
            ON M.COMP_CD = '01'
           AND M.GOOS_CD = A.GOOS_CD
          JOIN MA0030C B
            ON B.COMP_CD = M.COMP_CD
           AND B.BRAN_CD = M.BRAN_CD
          LEFT JOIN MA3118I V
            ON V.COMP_CD = '01'
           AND V.GOOS_CD = A.GOOS_CD
        UNION ALL
        -- GWP (물품구분 D, 금액 0)
        SELECT 'W' AS GBN
             , A.COMP_CD
             , A.STOR_CD
             , A.BILL_NO
             , A.SEQ
             , A.GOOS_CD
             , 'GWP' AS MATCH_BY
             , 'D' AS ITEM_TYPE
             , WP.HS_CD AS HS_CODE
             , A.GOOS_CD AS ITEM_CODE
             , WP.CSTM_GOOS_NM AS ITEM_NAME
             , A.QTY AS ITEM_QTY
             , 0 AS ITEM_COST
             , 0 AS ITEM_AMOUNT
             , '' AS MAKE_TYPE
             , '1' AS EVENT_TYPE_CODE
             , 0 AS ITEM_COST_KRW
             , 0 AS NORM_UNIT_PRICE_USD
             , 0 AS NORM_UNIT_PRICE_KRW
             , WP.GOOS_CAPA || '' AS CAPACITY
             , WM.BRAN_CD AS BRAND_CODE
             , WB.BRAN_NM AS BRAND_NAME
             , WP.SIZE_UNIT_CD AS UNIT_CODE
             , WI.MNGE_LVL_CD AS GWP_PRODUCT_GRADE
             , '' AS GWP_LINK_ITEM_CODE
             , 'EA' AS QTY_UNIT_CODE
          FROM W_LINE A
          JOIN WM0310C WM
            ON WM.COMP_CD = '01'
           AND WM.GOOS_CD = A.GOOS_CD
          LEFT JOIN MA0030C WB
            ON WB.COMP_CD = WM.COMP_CD
           AND WB.BRAN_CD = WM.BRAN_CD
          LEFT JOIN WM0314C WP
            ON WP.COMP_CD = '01'
           AND WP.GOOS_CD = A.GOOS_CD
          LEFT JOIN WM0310I WI
            ON WI.COMP_CD = '01'
           AND WI.GOOS_CD = A.GOOS_CD
    )
    SELECT
           -- Header
           H.COMP_CD
         , H.STOR_CD
         , H.SALE_DT
         , H.POS_NO
         , H.RCPT_NO
         , H.BILL_NO
         , H.STOR_NM
         , H.BOND_GRN_CD AS WH_CODE
         , 'E' AS DECL_TYPE
         , H.SALE_DT || NVL(RPAD(H.SYSM_TM, 6, '0'), '000000') AS SALE_DATE
         , 'E' AS DELIV_METHOD
         , CASE WHEN H.NATI_CD = 'KOR' THEN '1' ELSE '2' END AS DOMESTIC_TYPE
         , H.CUST_NM AS BUYER_NAME                                                       -- ※ 복호화 함수
         , NA.COMM_PROP_CONT_1 AS NATIONALITY
         , CASE WHEN H.PSPT_NO IS NOT NULL THEN '1' END AS PERSONAL_TYPE
         , H.PSPT_NO AS PERSONAL_VALUE                                                   -- ※ 복호화 함수
         , H.BIRT_DT
         , H.DPAT_DT
         , H.OPEN_NM
         , ROUND(NVL(X.TRD_STD_EXCH_RTE, 0), 2) AS EXCHANGE_RATE
         , CASE WHEN H.SALE_CRS_CLS_CD = 'OFF' THEN 'N' ELSE 'Y' END AS ELECTRONIC_COMMERCE_YN
         , CASE WHEN H.GOOS_LOC_CLS_CD IN ('02', '12') THEN T.SHED_CD END AS CARRYOUT_LOC
         , N.COMM_PROP_CONT_1 || N.COMM_PROP_CONT_2 || H.BOND_GRN_CD
           || TO_CHAR(SYSDATE, 'YY') || 'C' AS NO_PREFIX
         , H.PRIORITY
         , H.BILL_PROC_CLS_CD
         , H.GOOS_LOC_CLS_CD
         , H.NATI_CD
         , H.NET_SELL_DOLR_AMT
           -- Detail
         , D.GBN
         , D.SEQ
         , D.GOOS_CD
         , D.MATCH_BY
         , D.ITEM_TYPE
         , D.HS_CODE
         , D.ITEM_CODE
         , D.ITEM_NAME
         , US_OWNER.FN_IF_CSTM_STDZ_CONT(D.ITEM_CODE) AS ITEM_NORM            -- 규격 : 세관상품코드 기준 (SA0107D 동일)
         , D.ITEM_QTY
         , D.ITEM_COST
         , D.ITEM_AMOUNT
         , D.MAKE_TYPE
         , D.EVENT_TYPE_CODE
         , D.ITEM_COST_KRW
         , D.NORM_UNIT_PRICE_USD
         , D.NORM_UNIT_PRICE_KRW
         , D.CAPACITY
         , D.BRAND_CODE
         , D.BRAND_NAME
         , D.UNIT_CODE
         , D.GWP_PRODUCT_GRADE
         , D.GWP_LINK_ITEM_CODE
         , D.QTY_UNIT_CODE
      FROM TT_SALE_BILL H
      JOIN DTL D
        ON D.COMP_CD = H.COMP_CD
       AND D.STOR_CD = H.STOR_CD
       AND D.BILL_NO = H.BILL_NO
      LEFT JOIN MA0151D N
        ON N.COMP_CD = '01'
       AND N.WRK_MDUL_CD = 'MA'
       AND N.COMM_CTG_CD = 'MA041'
       AND N.COMM_CTG_DTL_CD = H.BOND_GRN_CD
      LEFT JOIN MA0151D NA
        ON NA.COMP_CD = '01'
       AND NA.WRK_MDUL_CD = 'MA'
       AND NA.COMM_CTG_CD = 'MA024'
       AND NA.COMM_CTG_DTL_CD = H.NATI_CD
      LEFT JOIN TONG T
        ON T.CORN_CD = NVL(H.ISSU_CORN_CD, H.STOC_CORN_CD)                             -- 출고코너 우선, 없으면 재고코너
      LEFT JOIN EXCH X
        ON X.SALE_STD_DT = H.SALE_DT
     ORDER BY H.PRIORITY, H.DPAT_DT, H.SALE_DT, H.BILL_NO, D.GBN, D.SEQ
;

BEGIN
    DBMS_OUTPUT.ENABLE(NULL);

    SELECT COUNT(*) INTO V_EXIST FROM TMP_SALES_H;
    IF V_EXIST > 0 THEN
        RAISE_APPLICATION_ERROR(-20001, 'TMP_SALES_H 에 이미 데이터 있음 → DELETE 후 실행');
    END IF;

    FOR R IN C_SRC LOOP
        V_CUR_BILL := R.BILL_NO;

        -- 교환권이 바뀌는 행 : 채번 1번 + Header 1건
        IF V_PREV_BILL IS NULL OR V_PREV_BILL <> R.STOR_CD || '|' || R.BILL_NO THEN

            IF R.NO_PREFIX IS NULL OR LENGTH(R.NO_PREFIX) < 16 THEN
                RAISE_APPLICATION_ERROR(-20002, '채번 접두 이상 (MA041 세관·과 코드 확인) : ' || R.WH_CODE);
            END IF;

            V_DECL_NO := FN_MA_AUTO_NO(R.COMP_CD, 'MA76', R.NO_PREFIX, V_REGR_ID);   -- ★ 채번

            INSERT INTO TMP_SALES_H
            (
                  DECLARATION_NO, WH_CODE, DOC_TYPE, DECLARATION_DATE, AMEND_TYPE, DECLARATION_TYPE, STATUS, C_DATETIME
                , SALE_DATE, ITEM_AMEND_TYPE, DELIVERY_METHOD, DOMESTIC_TYPE, BUYER_NAME, NATIONALITY, EXCHANGE_NO
                , PERSONAL_TYPE, PERSONAL_VALUE, BIRTH_DATE, DEPARTURE_ARRIVE_TYPE, DEPARTURE_ARRIVE_DATE, FLIGHT_NO
                , EXCHANGE_RATE, ELECTRONIC_COMMERCE_YN, CARRYOUT_LOC, NO_PREFIX
                , REF_COMP_CD, REF_STOR_CD, REF_SALE_DT, REF_POS_NO, REF_RCPT_NO
                , REF_PRIORITY, REF_BILL_STAT, REF_GOOS_LOC, REF_NATI_CD, REF_NET_USD
            )
            VALUES
            (
                  V_DECL_NO, R.WH_CODE, 'DL8', V_DECL_DT, NULL, R.DECL_TYPE, 'A1', SYSDATE
                , R.SALE_DATE, NULL, R.DELIV_METHOD, R.DOMESTIC_TYPE, R.BUYER_NAME, R.NATIONALITY, R.BILL_NO
                , R.PERSONAL_TYPE, R.PERSONAL_VALUE, R.BIRT_DT, 'D', R.DPAT_DT, R.OPEN_NM
                , R.EXCHANGE_RATE, R.ELECTRONIC_COMMERCE_YN, R.CARRYOUT_LOC, R.NO_PREFIX
                , R.COMP_CD, R.STOR_CD, R.SALE_DT, R.POS_NO, R.RCPT_NO
                , R.PRIORITY, R.BILL_PROC_CLS_CD, R.GOOS_LOC_CLS_CD, R.NATI_CD, R.NET_SELL_DOLR_AMT
            );

            V_PREV_BILL := R.STOR_CD || '|' || R.BILL_NO;
            V_SEQ       := 0;
            V_H_CNT     := V_H_CNT + 1;
        END IF;

        -- 모든 행 : Detail (같은 신고번호)
        V_SEQ := V_SEQ + 1;

        INSERT INTO TMP_SALES_D
        (
              DECLARATION_NO, WH_CODE, DOC_TYPE, DOC_SEQ, RAMEND_TYPE, ITEM_TYPE, HS_CODE, ITEM_CODE, ITEM_NAME
            , ITEM_NORM, ITEM_QTY, ITEM_COST, ITEM_AMOUNT, MAKE_TYPE, EVENT_TYPE_CODE, ITEM_COST_KRW
            , NORM_UNIT_PRICE_USD, NORM_UNIT_PRICE_KRW, CAPACITY, BRAND_CODE, BRAND_NAME, UNIT_CODE
            , GWP_PRODUCT_GRADE, GWP_LINK_ITEM_CODE, QTY_UNIT_CODE
            , REF_EXCHANGE_NO, REF_GOOS_GWP, REF_GOOS_CD
        )
        VALUES
        (
              V_DECL_NO, R.WH_CODE, 'DL8', V_SEQ, NULL, R.ITEM_TYPE, R.HS_CODE, R.ITEM_CODE, R.ITEM_NAME
            , R.ITEM_NORM, R.ITEM_QTY, R.ITEM_COST, R.ITEM_AMOUNT, R.MAKE_TYPE, R.EVENT_TYPE_CODE, R.ITEM_COST_KRW
            , R.NORM_UNIT_PRICE_USD, R.NORM_UNIT_PRICE_KRW, R.CAPACITY, R.BRAND_CODE, R.BRAND_NAME, R.UNIT_CODE
            , R.GWP_PRODUCT_GRADE, R.GWP_LINK_ITEM_CODE, R.QTY_UNIT_CODE
            , R.BILL_NO, DECODE(R.GBN, 'G', '상품', 'GWP'), R.GOOS_CD
        );

        V_D_CNT := V_D_CNT + 1;
    END LOOP;

    DBMS_OUTPUT.PUT_LINE('판매미신고 SUCCESS');
    DBMS_OUTPUT.PUT_LINE('Header(교환권)  = ' || V_H_CNT);
    DBMS_OUTPUT.PUT_LINE('Detail(품목)    = ' || V_D_CNT);

    IF V_DRY_RUN = 'Y' THEN
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('DRY RUN 은 채번 때문에 완전한 ROLLBACK 이 안 됨 → 개발기에서 테스트');
    ELSE
        DBMS_OUTPUT.PUT_LINE('반영됨 → 건수 확인 후 COMMIT');
    END IF;

EXCEPTION
    WHEN OTHERS THEN
        ROLLBACK;
        DBMS_OUTPUT.PUT_LINE('FAIL → 마지막 채번 이후분만 ROLLBACK → TMP DELETE 후 재실행');
        DBMS_OUTPUT.PUT_LINE('실패 교환권 : ' || V_CUR_BILL);
        DBMS_OUTPUT.PUT_LINE(SQLERRM);
        RAISE;
END;
/

/* 다시 돌릴 때 (TMP 만 지움, 이미 나간 번호는 돌아오지 않음)
DELETE FROM TMP_SALES_D;
DELETE FROM TMP_SALES_H;
COMMIT;
*/



/* ==========================================================================
   4) 검증 — 모두 0건이면 정상
   ========================================================================== */
-- 4-1. Header 만 있고 Detail 없는 신고서 / Detail 만 있는 신고서
SELECT 'H_NO_D'         AS CHK
     , H.DECLARATION_NO
     , H.EXCHANGE_NO
  FROM TMP_SALES_H H
 WHERE NOT EXISTS (SELECT 1 FROM TMP_SALES_D D WHERE D.DECLARATION_NO = H.DECLARATION_NO AND D.WH_CODE = H.WH_CODE)
UNION ALL
SELECT DISTINCT 'D_NO_H'
     , D.DECLARATION_NO
     , D.REF_EXCHANGE_NO
  FROM TMP_SALES_D D
 WHERE NOT EXISTS (SELECT 1 FROM TMP_SALES_H H WHERE H.DECLARATION_NO = D.DECLARATION_NO AND H.WH_CODE = D.WH_CODE);

-- 4-2. 신고번호 비었거나 중복 / 교환권 중복
SELECT 'NO_NULL'        AS CHK, COUNT(*) AS CNT FROM TMP_SALES_H WHERE DECLARATION_NO IS NULL
UNION ALL
SELECT 'NO_DUP'         , COUNT(*) FROM (SELECT DECLARATION_NO FROM TMP_SALES_H GROUP BY DECLARATION_NO HAVING COUNT(*) > 1)
UNION ALL
SELECT 'BILL_DUP'       , COUNT(*) FROM (SELECT EXCHANGE_NO FROM TMP_SALES_H GROUP BY EXCHANGE_NO HAVING COUNT(*) > 1)
UNION ALL
SELECT 'D_KEY_DUP'      , COUNT(*) FROM (SELECT DECLARATION_NO, DOC_SEQ FROM TMP_SALES_D GROUP BY DECLARATION_NO, DOC_SEQ HAVING COUNT(*) > 1);

-- 4-3. 필수값 누락 (Detail)
SELECT SUM(CASE WHEN ITEM_TYPE   IS NULL THEN 1 ELSE 0 END) AS NO_ITEM_TYPE
     , SUM(CASE WHEN HS_CODE     IS NULL THEN 1 ELSE 0 END) AS NO_HS_CODE
     , SUM(CASE WHEN ITEM_CODE   IS NULL THEN 1 ELSE 0 END) AS NO_ITEM_CODE
     , SUM(CASE WHEN ITEM_NAME   IS NULL THEN 1 ELSE 0 END) AS NO_ITEM_NAME
     , SUM(CASE WHEN ITEM_NORM   IS NULL THEN 1 ELSE 0 END) AS NO_ITEM_NORM
     , SUM(CASE WHEN MAKE_TYPE   IS NULL THEN 1 ELSE 0 END) AS NO_MAKE_TYPE
     , SUM(CASE WHEN BRAND_CODE  IS NULL THEN 1 ELSE 0 END) AS NO_BRAND_CODE
     , SUM(CASE WHEN BRAND_NAME  IS NULL THEN 1 ELSE 0 END) AS NO_BRAND_NAME
     , COUNT(*)                                             AS TOTAL
  FROM TMP_SALES_D;

-- 4-4. 우선순위별 건수 (당일 출국 먼저 확인)
SELECT H.REF_PRIORITY
     , COUNT(DISTINCT H.DECLARATION_NO) AS DECL_CNT
     , COUNT(D.DOC_SEQ)                 AS ITEM_CNT
     , SUM(D.ITEM_QTY)                  AS QTY
     , SUM(D.ITEM_AMOUNT)               AS USD
  FROM TMP_SALES_H H
  LEFT JOIN TMP_SALES_D D
    ON D.DECLARATION_NO = H.DECLARATION_NO
   AND D.WH_CODE        = H.WH_CODE
 GROUP BY H.REF_PRIORITY
 ORDER BY 1;


-- 4-5. 마스터 조인으로 빠진 라인 (0 이어야 함)
SELECT 'G' AS GBN, COUNT(*) AS DROP_CNT
  FROM TT_SALE_BILL A
     , SA0103D C
 WHERE A.COMP_CD = C.COMP_CD
   AND A.STOR_CD = C.STOR_CD
   AND A.SALE_DT = C.SALE_DT
   AND A.POS_NO  = C.POS_NO
   AND A.RCPT_NO = C.RCPT_NO
   AND NVL(C.SALE_CNCL_YN, 'N') = 'N'
   AND NOT EXISTS (SELECT 1
                     FROM MA0040C M
                        , MA0030C B
                    WHERE M.COMP_CD = '01'
                      AND M.GOOS_CD = C.GOOS_CD
                      AND B.COMP_CD = M.COMP_CD
                      AND B.BRAN_CD = M.BRAN_CD)
UNION ALL
SELECT 'W', COUNT(*)
  FROM TT_SALE_BILL A
     , SA0109D G
 WHERE A.COMP_CD = G.COMP_CD
   AND A.STOR_CD = G.STOR_CD
   AND A.SALE_DT = G.SALE_DT
   AND A.POS_NO  = G.POS_NO
   AND A.RCPT_NO = G.RCPT_NO
   AND NOT EXISTS (SELECT 1 FROM WM0310C W WHERE W.COMP_CD = '01' AND W.GOOS_CD = G.GOOS_CD);


/* ==========================================================================
   5) 본테이블 적재 — Header 먼저, Detail 나중 (우선순위 순)
   ========================================================================== */
INSERT INTO SR_Sales_H
(
      declaration_no, wh_code, doc_type, declaration_date, amend_type, declaration_type, status, c_datetime
    , sale_date, item_amend_type, delivery_method, domestic_type, buyer_name, nationality, exchange_no
    , personal_type, personal_value, birth_date, departure_arrive_type, departure_arrive_date, flight_no
    , exchange_rate, electronic_commerce_yn, carryout_loc
)
SELECT DECLARATION_NO, WH_CODE, DOC_TYPE, DECLARATION_DATE, AMEND_TYPE, DECLARATION_TYPE, STATUS, SYSDATE
     , SALE_DATE, ITEM_AMEND_TYPE, DELIVERY_METHOD, DOMESTIC_TYPE, BUYER_NAME, NATIONALITY, EXCHANGE_NO
     , PERSONAL_TYPE, PERSONAL_VALUE, BIRTH_DATE, DEPARTURE_ARRIVE_TYPE, DEPARTURE_ARRIVE_DATE, FLIGHT_NO
     , EXCHANGE_RATE, ELECTRONIC_COMMERCE_YN, CARRYOUT_LOC
  FROM TMP_SALES_H
 ORDER BY REF_PRIORITY, DECLARATION_NO;

INSERT INTO SR_Sales_D
(
      declaration_no, wh_code, doc_type, doc_seq, ramend_type, item_type, hs_code, item_code, item_name
    , item_norm, item_qty, item_cost, item_amount, make_type, event_type_code, item_cost_krw
    , norm_unit_price_usd, norm_unit_price_krw, capacity, brand_code, brand_name, unit_code
    , gwp_product_grade, gwp_link_item_code, qty_unit_code
)
SELECT D.DECLARATION_NO, D.WH_CODE, D.DOC_TYPE, D.DOC_SEQ, D.RAMEND_TYPE, D.ITEM_TYPE, D.HS_CODE, D.ITEM_CODE, D.ITEM_NAME
     , D.ITEM_NORM, D.ITEM_QTY, D.ITEM_COST, D.ITEM_AMOUNT, D.MAKE_TYPE, D.EVENT_TYPE_CODE, D.ITEM_COST_KRW
     , D.NORM_UNIT_PRICE_USD, D.NORM_UNIT_PRICE_KRW, TO_NUMBER(D.CAPACITY), D.BRAND_CODE, D.BRAND_NAME, D.UNIT_CODE
     , D.GWP_PRODUCT_GRADE, D.GWP_LINK_ITEM_CODE, D.QTY_UNIT_CODE
  FROM TMP_SALES_D D
  JOIN TMP_SALES_H H
    ON H.DECLARATION_NO = D.DECLARATION_NO
   AND H.WH_CODE        = D.WH_CODE
 ORDER BY H.REF_PRIORITY, D.DECLARATION_NO, D.DOC_SEQ;

-- 건수 확인 후 COMMIT
