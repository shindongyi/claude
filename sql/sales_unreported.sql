/* ==========================================================================
   판매미신고 마이그 — 판매(정정)신고서 SR_Sales_H / SR_Sales_D
   --------------------------------------------------------------------------
   [요구사항 — 2026-12-01 고객 정리]
   배경   : 12/1 오픈 시 이전에 인도된 분은 판매신고를 안 했었음
            → 판매취소 때 반입신고(판매취소 EDI = 물품반입신고)를 하려면 교환권번호가 들어가야 함
            → 판매취소 EDI 에서 판매정정신고가 늦게 나가는 문제
   본점   : 매출·판매취소가 확정되지 않은 모든 교환권을 판매신고 마이그 대상으로
            빌상태   01 면장등록 / 02 면장확정
            상품위치 01 점포 / 02 통물 / 11 점미래보세 / 12 통물미래보세
            BO0101L 조인해서 신고 확정 안 된 것만 (DONE_BILL 제외)
            단, 인도장 다녀온 건은 판매 마이그 안 함 (VISIT_BILL 제외)
            당일 출국 건 우선순위 높음 : 당일(신고일) 출국 1 → 이후 출국 2 → 출국일 지남·없음 3
   인천   : 마이그 아님. 전일 21시~당일 6시 매출을 배치로 돌리면 12/1 일자로 나가는지 확인
            → 전용 배치 (이 파일 범위 밖)

   신고번호 : FN_MA_AUTO_NO( 회사코드, 'MA76'(판매신고)
                           , 세관(MA041 속성1) || 과(MA041 속성2) || 보세구역 || YY || 'C'
                           , 등록자ID )
              커서 1개로 교환권 × 품목을 한 번에 조회
              → 교환권이 바뀌는 행 : 채번 1번 + Header 1건 / 모든 행 : Detail
              ※ 함수가 내부에서 COMMIT → DRY RUN 이 완전한 ROLLBACK 이 안 됨 (개발기에서 테스트)

   순서   : 1) TEMP DDL
            2) PL/SQL 적재 + 채번
            4) 검증
            5) 본테이블 적재
   ========================================================================== */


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
   2) PL/SQL 적재 + 채번 — 커서 1개 (교환권 × 품목)
   --------------------------------------------------------------------------
   V_BASE_DT : 매출·취소·신고확정·인도장 이력 판정 기준 (11/30)
   V_DECL_DT : Header 4번 신고일자 + 당일 출국 판정 (출국일 = 신고일 → 우선 1)
   ※ BO0101L 컬럼명(DONE_BILL)과 인도장 판정(VISIT_BILL)은 실제 테이블 보고 맞출 것
   ========================================================================== */
DECLARE
    V_DRY_RUN     VARCHAR2(1)  := 'Y';            -- Y: 끝나고 ROLLBACK (채번분 제외) / N: 반영
    V_REGR_ID     VARCHAR2(10) := 'MIG';          -- 채번 등록자 (확인)
    V_BASE_DT     VARCHAR2(8)  := '20261130';     -- 기준일
    V_DECL_DT     VARCHAR2(8)  := '20261201';     -- 신고일자

    V_DECL_NO     VARCHAR2(27);
    V_PREV_BILL   VARCHAR2(60);
    V_SEQ         NUMBER := 0;
    V_H_CNT       NUMBER := 0;
    V_D_CNT       NUMBER := 0;
    V_EXIST       NUMBER;
    V_CUR_BILL    VARCHAR2(30);

    CURSOR C_SRC IS
    WITH
    BOND AS (
        SELECT '05' AS STOR_CD, '01022006' AS BOND_GRN_CD, 'E' AS DECL_TYPE, 'E' AS DELIV_METHOD FROM DUAL
    ),
    TONG AS (
        SELECT '961' AS CORN_CD, '04077090' AS SHED_CD FROM DUAL UNION ALL      -- 제2 통합물류센터
        SELECT '965' AS CORN_CD, '04077137' AS SHED_CD FROM DUAL                -- 은산 통합물류센터
    ),
    EXCH AS (
        SELECT X.SALE_STD_DT
             , MAX(X.TRD_STD_EXCH_RTE) KEEP (DENSE_RANK LAST ORDER BY X.EXCH_RTE_NOTI_DT) AS TRD_STD_EXCH_RTE
          FROM MA0140I X
         WHERE X.COMP_CD = '01'
           AND X.CUR_CD  = 'USD'
           AND X.SALE_STD_DT IS NOT NULL
         GROUP BY X.SALE_STD_DT
    ),
    -- ★ 신규 : 판매신고 확정된 교환권 (BO0101L) → 제외
    DONE_BILL AS (
        SELECT DISTINCT
               K.COMP_CD
             , K.STOR_CD
             , K.BILL_NO
          FROM BO0101L K
         WHERE K.COMP_CD = '01'
           AND K.STOR_CD = '05'
           AND K.FIX_YN  = 'Y'                                          -- ※ 신고확정 컬럼/값 확인
    ),
    -- ★ 신규 : 인도장 다녀온 교환권 (미인도 반입면장 06/76/86 확정통보 G1) → 제외
    VISIT_BILL AS (
        SELECT DISTINCT
               BD.COMP_CD
             , BD.STOR_CD
             , BD.BILL_NO
          FROM BO0110M BM
             , BO0110D BD
             , IFWM11M IM
         WHERE BM.COMP_CD           = BD.COMP_CD
           AND BM.STOR_CD           = BD.STOR_CD
           AND BM.BOND_TRAN_MNGE_NO = BD.BOND_TRAN_MNGE_NO
           AND BM.COMP_CD           = IM.COMP_CD
           AND BM.EDI_RPT_NO        = IM.EDI_RPT_NO
           AND IM.EDI_DOC_STAT_CD   = 'G1'
           AND BM.PMIT_CLS_CD      IN ('06', '76', '86')                -- ※ 인도장 반출 면장까지 넣을지 확인
           AND NVL(BM.DEL_YN, 'N')  = 'N'
           AND BM.COMP_CD           = '01'
           AND IM.EDI_RPT_DT       <= V_BASE_DT
    ),
    -- ① 대상 교환권
    BILL AS (
        SELECT A.*
             , B.BOND_GRN_CD
             , B.DECL_TYPE
             , B.DELIV_METHOD
             , CASE WHEN A.DPAT_DT = V_DECL_DT THEN 1
                    WHEN A.DPAT_DT > V_DECL_DT THEN 2
                    ELSE 3 END                 AS PRIORITY
          FROM SA0100M A
          JOIN BOND B
            ON B.STOR_CD = A.STOR_CD
         WHERE A.COMP_CD          = '01'
           AND A.SALE_TYPE_CD     = '1'
           AND A.SALE_DT         <= V_BASE_DT
           AND A.BILL_PROC_CLS_CD IN ('01', '02')
           AND A.GOOS_LOC_CLS_CD  IN ('01', '02', '11', '12')
           AND NOT EXISTS (SELECT 1                                     -- 판매취소 아닌 것
                             FROM SA0100M E
                            WHERE E.COMP_CD       = A.COMP_CD
                              AND E.STOR_CD       = A.STOR_CD
                              AND E.BILL_NO       = A.BILL_NO
                              AND E.SALE_TYPE_CD != A.SALE_TYPE_CD
                              AND E.SALE_DT      <= V_BASE_DT)
           AND NOT EXISTS (SELECT 1                                     -- ★ 신고 확정 안 된 것
                             FROM DONE_BILL K
                            WHERE K.COMP_CD = A.COMP_CD
                              AND K.STOR_CD = A.STOR_CD
                              AND K.BILL_NO = A.BILL_NO)
           AND NOT EXISTS (SELECT 1                                     -- ★ 인도장 안 다녀온 것
                             FROM VISIT_BILL V
                            WHERE V.COMP_CD = A.COMP_CD
                              AND V.STOR_CD = A.STOR_CD
                              AND V.BILL_NO = A.BILL_NO)
    ),
    -- ② 품목 : 상품 + GWP
    LINES AS (
        SELECT 'G'                 AS KIND
             , B.COMP_CD
             , B.STOR_CD
             , B.SALE_DT
             , B.POS_NO
             , B.RCPT_NO
             , C.SEQ
             , C.GOOS_CD
             , C.AGIG_CD
             , C.GOOS_QTY          AS QTY
             , C.NET_SELL_DOLR_AMT
             , C.NET_SELL_WON_AMT
             , C.SALE_DOLR_UCST
             , C.SALE_WON_UCST
             , C.DC_EVT_CD_1
          FROM BILL B
          JOIN SA0103D C
            ON C.COMP_CD = B.COMP_CD
           AND C.STOR_CD = B.STOR_CD
           AND C.SALE_DT = B.SALE_DT
           AND C.POS_NO  = B.POS_NO
           AND C.RCPT_NO = B.RCPT_NO
         WHERE NVL(C.SALE_CNCL_YN, 'N') = 'N'
        UNION ALL
        SELECT 'W'
             , B.COMP_CD
             , B.STOR_CD
             , B.SALE_DT
             , B.POS_NO
             , B.RCPT_NO
             , G.SEQ
             , G.GOOS_CD
             , NULL
             , G.PMNT_QTY
             , 0
             , 0
             , 0
             , 0
             , NULL
          FROM BILL B
          JOIN SA0109D G
            ON G.COMP_CD = B.COMP_CD
           AND G.STOR_CD = B.STOR_CD
           AND G.SALE_DT = B.SALE_DT
           AND G.POS_NO  = B.POS_NO
           AND G.RCPT_NO = B.RCPT_NO
    ),
    -- ③ 물품구분 (환급코드) 먼저 계산 → MA9301C 조인에 사용
    TYPED AS (
        SELECT L.*
             , CASE WHEN L.KIND = 'W'                  THEN 'D'
                    WHEN SUBSTR(L.AGIG_CD, 6, 1) = '1' THEN 'W'
                    WHEN M0.GOOS_TYPE_CD = '1'         THEN 'T'
                    ELSE 'D' END                       AS ITEM_TYPE
          FROM LINES L
          LEFT JOIN MA0040C M0
            ON L.KIND     = 'G'
           AND M0.COMP_CD = '01'
           AND M0.GOOS_CD = L.GOOS_CD
    )
    SELECT
           -- Header 용
           B.COMP_CD
         , B.STOR_CD
         , B.SALE_DT
         , B.POS_NO
         , B.RCPT_NO
         , B.BILL_NO
         , B.BOND_GRN_CD                                                  AS WH_CODE
         , B.DECL_TYPE
         , B.SALE_DT || NVL(RPAD(B.SYSM_TM, 6, '0'), '000000')            AS SALE_DATE
         , B.DELIV_METHOD
         , CASE WHEN B.NATI_CD = 'KOR' THEN '1' ELSE '2' END              AS DOMESTIC_TYPE
         , B.CUST_NM                                                      AS BUYER_NAME            -- ※ 복호화 함수
         , NA.COMM_PROP_CONT_1                                            AS NATIONALITY
         , CASE WHEN B.PSPT_NO IS NOT NULL THEN '1' END                   AS PERSONAL_TYPE
         , B.PSPT_NO                                                      AS PERSONAL_VALUE        -- ※ 복호화 함수
         , B.BIRT_DT
         , B.DPAT_DT
         , B.OPEN_NM
         , ROUND(NVL(X.TRD_STD_EXCH_RTE, 0), 2)                           AS EXCHANGE_RATE
         , CASE WHEN B.SALE_CRS_CLS_CD = 'OFF' THEN 'N' ELSE 'Y' END      AS ELECTRONIC_COMMERCE_YN
         , CASE WHEN B.GOOS_LOC_CLS_CD IN ('02', '12') THEN T.SHED_CD END AS CARRYOUT_LOC
         , N.COMM_PROP_CONT_1 || N.COMM_PROP_CONT_2 || B.BOND_GRN_CD
           || TO_CHAR(SYSDATE, 'YY') || 'C'                               AS NO_PREFIX
         , B.PRIORITY
         , B.BILL_PROC_CLS_CD
         , B.GOOS_LOC_CLS_CD
         , B.NATI_CD
         , B.NET_SELL_DOLR_AMT
           -- Detail 용
         , L.KIND
         , L.GOOS_CD
         , L.ITEM_TYPE
         , NVL(RF.CSTM_GOOS_CD, L.GOOS_CD)                                           AS ITEM_CODE
         , CASE L.KIND WHEN 'W' THEN WP.HS_CD ELSE M.HS_CD END                       AS HS_CODE
         , CASE L.KIND WHEN 'W' THEN WP.CSTM_GOOS_NM
                       ELSE BR.BRAN_NM || ' ' || M.REF_NO || ' ' || M.GOOS_NM END    AS ITEM_NAME
         , CASE L.KIND WHEN 'W' THEN WP.STDZ_CONT ELSE M.STDZ_CONT END               AS ITEM_NORM
         , L.QTY                                                                     AS ITEM_QTY
         , CASE WHEN L.KIND = 'W' OR NVL(L.QTY, 0) = 0 THEN 0
                ELSE ROUND(L.NET_SELL_DOLR_AMT / L.QTY, 2) END                       AS ITEM_COST
         , CASE L.KIND WHEN 'W' THEN 0 ELSE ROUND(L.NET_SELL_DOLR_AMT, 2) END        AS ITEM_AMOUNT
         , CASE WHEN L.KIND = 'G' AND M.GOOS_TYPE_CD = '1' THEN 'B' END              AS MAKE_TYPE
         , CASE WHEN L.DC_EVT_CD_1 IS NOT NULL THEN '2' ELSE '1' END                 AS EVENT_TYPE_CODE
         , CASE WHEN L.KIND = 'W' OR NVL(L.QTY, 0) = 0 THEN 0
                ELSE ROUND(L.NET_SELL_WON_AMT / L.QTY) END                           AS ITEM_COST_KRW
         , CASE L.KIND WHEN 'W' THEN 0 ELSE L.SALE_DOLR_UCST END                     AS NORM_UNIT_PRICE_USD
         , CASE L.KIND WHEN 'W' THEN 0 ELSE L.SALE_WON_UCST END                      AS NORM_UNIT_PRICE_KRW
         , CASE L.KIND WHEN 'W' THEN WP.GOOS_CAPA ELSE V.GOOS_CAPA END               AS CAPACITY
         , CASE L.KIND WHEN 'W' THEN WM.BRAN_CD ELSE M.BRAN_CD END                   AS BRAND_CODE
         , CASE L.KIND WHEN 'W' THEN WB.BRAN_NM ELSE BR.BRAN_NM END                  AS BRAND_NAME
         , CASE L.KIND WHEN 'W' THEN WP.SIZE_UNIT_CD ELSE M.UNIT END                 AS UNIT_CODE
         , CASE L.KIND WHEN 'W' THEN WI.MNGE_LVL_CD END                              AS GWP_PRODUCT_GRADE
      FROM BILL B
      JOIN TYPED L
        ON L.COMP_CD = B.COMP_CD
       AND L.STOR_CD = B.STOR_CD
       AND L.SALE_DT = B.SALE_DT
       AND L.POS_NO  = B.POS_NO
       AND L.RCPT_NO = B.RCPT_NO
      LEFT JOIN MA0151D N
        ON N.COMP_CD         = '01'
       AND N.WRK_MDUL_CD     = 'MA'
       AND N.COMM_CTG_CD     = 'MA041'
       AND N.COMM_CTG_DTL_CD = B.BOND_GRN_CD
      LEFT JOIN MA0151D NA
        ON NA.COMP_CD         = '01'
       AND NA.WRK_MDUL_CD     = 'MA'
       AND NA.COMM_CTG_CD     = 'MA024'
       AND NA.COMM_CTG_DTL_CD = B.NATI_CD
      LEFT JOIN TONG T
        ON T.CORN_CD = B.STOC_CORN_CD
      LEFT JOIN EXCH X
        ON X.SALE_STD_DT = B.SALE_DT
      LEFT JOIN MA0040C M
        ON L.KIND    = 'G'
       AND M.COMP_CD = '01'
       AND M.GOOS_CD = L.GOOS_CD
      LEFT JOIN MA0030C BR
        ON BR.COMP_CD = M.COMP_CD
       AND BR.BRAN_CD = M.BRAN_CD
      LEFT JOIN MA3118I V
        ON L.KIND    = 'G'
       AND V.COMP_CD = '01'
       AND V.GOOS_CD = L.GOOS_CD
      LEFT JOIN WM0310C WM
        ON L.KIND     = 'W'
       AND WM.COMP_CD = '01'
       AND WM.GOOS_CD = L.GOOS_CD
      LEFT JOIN MA0030C WB
        ON WB.COMP_CD = WM.COMP_CD
       AND WB.BRAN_CD = WM.BRAN_CD
      LEFT JOIN WM0314C WP
        ON L.KIND     = 'W'
       AND WP.COMP_CD = '01'
       AND WP.GOOS_CD = L.GOOS_CD
      LEFT JOIN WM0310I WI
        ON L.KIND     = 'W'
       AND WI.COMP_CD = '01'
       AND WI.GOOS_CD = L.GOOS_CD
      LEFT JOIN MA9301C RF
        ON RF.COMP_CD            = '01'
       AND RF.USE_YN             = 'Y'
       AND RF.GOOS_CD            = L.GOOS_CD
       AND RF.CSTM_GOODS_TYPE_CD = L.ITEM_TYPE
     ORDER BY B.PRIORITY, B.DPAT_DT, B.SALE_DT, B.BILL_NO, L.KIND, L.SEQ;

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
            , R.GWP_PRODUCT_GRADE, NULL, 'EA'
            , R.BILL_NO, DECODE(R.KIND, 'G', '상품', 'GWP'), R.GOOS_CD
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
