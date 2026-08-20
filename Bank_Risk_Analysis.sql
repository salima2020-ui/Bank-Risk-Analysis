CREATE TABLE branch (
    branch_id         INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent_branch_id  INT REFERENCES branch(branch_id),
    name              VARCHAR(100) NOT NULL,
    region            VARCHAR(50),
    address           TEXT,
    phone             VARCHAR(20),
    status            VARCHAR(10) DEFAULT 'active' CHECK (status IN ('active', 'inactive', 'closed'))
);


CREATE TABLE customer (
    customer_id       INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    first_name        VARCHAR(50)  NOT NULL,
    last_name         VARCHAR(50)  NOT NULL,
    pin_code          CHAR(7)      UNIQUE NOT NULL,
    email             VARCHAR(100) UNIQUE,
    phone             VARCHAR(20),
    birth_date        DATE,
    status            VARCHAR(10)  DEFAULT 'active' CHECK (status IN ('active', 'inactive', 'blocked')),
    created_at        TIMESTAMP    DEFAULT NOW()
);

CREATE TABLE account (
    account_id        INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id       INT         NOT NULL REFERENCES customer(customer_id),
    branch_id         INT         REFERENCES branch(branch_id),
    iban              VARCHAR(28) UNIQUE NOT NULL,
    account_type      VARCHAR(20) NOT NULL CHECK (account_type IN ('checking', 'savings', 'deposit', 'credit')),
    currency          CHAR(3)     DEFAULT 'AZN' CHECK (currency IN ('AZN', 'USD', 'EUR', 'TRY', 'GBP')),
    balance           NUMERIC(15,2) DEFAULT 0.00,
    status            VARCHAR(10) DEFAULT 'active' CHECK (status IN ('active', 'blocked', 'closed')),
    opened_at         TIMESTAMP   DEFAULT NOW()
);

CREATE TABLE exchange_rate (
    rate_id           INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    currency_code     CHAR(3)      NOT NULL CHECK (currency_code IN ('USD', 'EUR', 'TRY', 'GBP', 'RUB')),
    azn_rate          NUMERIC(10,4) NOT NULL CHECK (azn_rate > 0),
    rate_date         DATE         DEFAULT CURRENT_DATE,
    source            VARCHAR(50)
);

CREATE TABLE transaction (
    transaction_id    INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sender_account_id INT          REFERENCES account(account_id),
    receiver_account_id INT        REFERENCES account(account_id),
    amount            NUMERIC(15,2) NOT NULL CHECK (amount > 0),
    currency          CHAR(3)      DEFAULT 'AZN' CHECK (currency IN ('AZN', 'USD', 'EUR', 'TRY', 'GBP')),
    transaction_type  VARCHAR(20)  CHECK (transaction_type IN ('card', 'internal_transfer', 'wire_transfer', 'loan_payment', 'withdrawal', 'deposit')),
    reference_no      VARCHAR(30)  UNIQUE,
    status            VARCHAR(15)  DEFAULT 'successful' CHECK (status IN ('successful', 'pending', 'cancelled', 'failed')),
    transaction_date  TIMESTAMP    DEFAULT NOW(),
    description       TEXT
);

CREATE OR REPLACE FUNCTION fn_update_account_balances()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
  
    IF NEW.sender_account_id IS NOT NULL THEN
        UPDATE account
        SET balance = balance - NEW.amount
        WHERE account_id = NEW.sender_account_id;
    END IF;

    IF NEW.receiver_account_id IS NOT NULL THEN
        UPDATE account
        SET balance = balance + NEW.amount
        WHERE account_id = NEW.receiver_account_id;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_update_account_balances
AFTER INSERT ON transaction
FOR EACH ROW
EXECUTE FUNCTION fn_update_account_balances();


CREATE OR REPLACE FUNCTION fn_check_sufficient_balance()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_sender_balance NUMERIC(15,2);
BEGIN
    IF NEW.sender_account_id IS NOT NULL THEN
        SELECT balance INTO v_sender_balance
        FROM account
        WHERE account_id = NEW.sender_account_id;

        IF v_sender_balance < NEW.amount THEN
            RAISE EXCEPTION 'Error: Insufficient balance! Current balance: %', v_sender_balance;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_check_sufficient_balance
BEFORE INSERT ON transaction
FOR EACH ROW
EXECUTE FUNCTION fn_check_sufficient_balance();


CREATE TABLE loan (
    loan_id           INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    customer_id       INT            NOT NULL REFERENCES customer(customer_id),
    account_id        INT            REFERENCES account(account_id),
    amount            NUMERIC(15,2)  NOT NULL CHECK (amount > 0),
    interest_rate     NUMERIC(5,2)   NOT NULL CHECK (interest_rate >= 0),
    term_months       INT            NOT NULL CHECK (term_months > 0),
    start_date        DATE           NOT NULL,
    end_date          DATE,
    status            VARCHAR(15)    DEFAULT 'active' CHECK (status IN ('active', 'closed', 'overdue', 'pending')),
    loan_type         VARCHAR(30)    CHECK (loan_type IN ('consumer', 'mortgage', 'auto', 'business'))
);

CREATE TABLE loan_schedule (
    schedule_id       INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    loan_id           INT           NOT NULL REFERENCES loan(loan_id),
    month_number      INT           NOT NULL CHECK (month_number > 0),
    payment_date      DATE          NOT NULL,
    principal_amount  NUMERIC(12,2) CHECK (principal_amount >= 0),
    interest_amount   NUMERIC(12,2) CHECK (interest_amount >= 0),
    total_payment     NUMERIC(12,2) CHECK (total_payment >= 0),
    remaining_balance NUMERIC(12,2) CHECK (remaining_balance >= 0),
    status            VARCHAR(15)   DEFAULT 'pending' CHECK (status IN ('pending', 'paid', 'overdue'))
);
DROP TABLE IF EXISTS loan_schedule CASCADE;
ALTER TABLE loan_schedule 
DROP CONSTRAINT IF EXISTS loan_schedule_status_check;

ALTER TABLE loan_schedule 
ADD CONSTRAINT loan_schedule_status_check 
CHECK (status IN ('pending', 'paid', 'overdue', 'partially_paid'));


CREATE OR REPLACE FUNCTION generate_loan_schedule()
RETURNS TRIGGER AS $$
DECLARE
    v_i INT;
    v_monthly_payment NUMERIC(12,2);
BEGIN
    v_monthly_payment := ROUND(NEW.amount / NEW.term_months, 2);

    FOR v_i IN 1..NEW.term_months LOOP
        INSERT INTO loan_schedule (
            loan_id,
            month_number,
            payment_date,
            principal_amount,
            interest_amount,
            total_payment,
            remaining_balance,
            status
        ) VALUES (
            NEW.loan_id,
            v_i,
            NEW.start_date + (v_i || ' month')::INTERVAL,
            v_monthly_payment,
            0,
            v_monthly_payment,
            0,
            'pending'
        );
    END LOOP;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

---DROP TRIGGER IF EXISTS trg_after_loan_insert ON loan;

CREATE TRIGGER trg_after_loan_insert
AFTER INSERT ON loan
FOR EACH ROW
EXECUTE FUNCTION generate_loan_schedule();

CREATE TABLE penalty (
    penalty_id        INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    loan_id           INT           NOT NULL REFERENCES loan(loan_id),
    schedule_id       INT           NOT NULL REFERENCES loan_schedule(schedule_id),
    overdue_days      INT           CHECK (overdue_days >= 0),
    penalty_amount    NUMERIC(12,2) CHECK (penalty_amount >= 0),
    calculated_at     DATE          DEFAULT CURRENT_DATE,
    is_paid           BOOLEAN       DEFAULT FALSE
);

CREATE OR REPLACE FUNCTION fn_trigger_calculate_daily_penalties()
RETURNS TRIGGER AS $$
BEGIN
    INSERT INTO penalty (loan_id, schedule_id, overdue_days, penalty_amount)
    SELECT 
        loan_id,
        schedule_id,
        CURRENT_DATE - payment_date AS overdue_days,
        ROUND(remaining_balance * 0.001 * (CURRENT_DATE - payment_date), 2) AS penalty_amount
    FROM loan_schedule
    WHERE status IN ('pending', 'partially_paid')
      AND payment_date < CURRENT_DATE;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

DROP TRIGGER IF EXISTS trg_calculate_daily_penalties ON transaction;

CREATE TRIGGER trg_calculate_daily_penalties
AFTER INSERT ON transaction
FOR EACH STATEMENT
EXECUTE FUNCTION fn_trigger_calculate_daily_penalties();

CREATE OR REPLACE FUNCTION fn_update_loan_payment()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_loan_id           BIGINT;
    v_schedule_id       BIGINT;
    v_payment_date      DATE;
    v_remaining_balance NUMERIC;
    v_overdue_days      INTEGER;
    v_penalty_amount    NUMERIC;
    v_accrued_penalty   NUMERIC;
    v_total_debt        NUMERIC;
    v_remaining_payment NUMERIC;
BEGIN
    v_remaining_payment := NEW.amount;

    SELECT loan_id
    INTO v_loan_id
    FROM loan
    WHERE account_id = NEW.receiver_account_id;

    IF v_loan_id IS NULL THEN
        RETURN NEW;
    END IF;

    WHILE v_remaining_payment > 0 LOOP

        SELECT
            schedule_id,
            payment_date,
            remaining_balance
        INTO
            v_schedule_id,
            v_payment_date,
            v_remaining_balance
        FROM loan_schedule
        WHERE loan_id = v_loan_id
          AND status IN ('pending', 'partially_paid')
        ORDER BY payment_date ASC
        LIMIT 1;

        IF v_schedule_id IS NULL THEN
            EXIT;
        END IF;

        IF CURRENT_DATE > v_payment_date THEN
            v_overdue_days := CURRENT_DATE - v_payment_date;
        ELSE
            v_overdue_days := 0;
        END IF;

        SELECT COALESCE(SUM(penalty_amount), 0)
        INTO v_accrued_penalty
        FROM penalty
        WHERE schedule_id = v_schedule_id;

        IF v_overdue_days > 0 THEN
            v_penalty_amount := ROUND(v_remaining_balance * 0.001 * v_overdue_days, 2);
        ELSE
            v_penalty_amount := 0;
        END IF;

        IF v_penalty_amount > 0 THEN
            INSERT INTO penalty (
                loan_id,
                schedule_id,
                overdue_days,
                penalty_amount
            )
            VALUES (
                v_loan_id,
                v_schedule_id,
                v_overdue_days,
                v_penalty_amount
            );
        END IF;

        v_total_debt := v_remaining_balance + v_accrued_penalty + v_penalty_amount;

        IF v_remaining_payment >= v_total_debt THEN

            UPDATE loan_schedule
            SET
                status = 'paid',
                remaining_balance = 0
            WHERE schedule_id = v_schedule_id;

            v_remaining_payment := v_remaining_payment - v_total_debt;

        ELSE

            UPDATE loan_schedule
            SET
                status = 'partially_paid',
                remaining_balance = v_remaining_balance - v_remaining_payment
            WHERE schedule_id = v_schedule_id;

            v_remaining_payment := 0;

        END IF;

    END LOOP;

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_update_loan_payment
AFTER INSERT ON transaction
FOR EACH ROW
EXECUTE FUNCTION fn_update_loan_payment();


CREATE TABLE card (
    card_id           INT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    account_id        INT         NOT NULL REFERENCES account(account_id),
    customer_id       INT         NOT NULL REFERENCES customer(customer_id),
    card_number       VARCHAR(19) UNIQUE NOT NULL,
    card_type         VARCHAR(10) CHECK (card_type IN ('debit', 'credit')),
    payment_system    VARCHAR(10) CHECK (payment_system IN ('Visa', 'Mastercard', 'Express')), 
    expiry_date       DATE,
    cvv_hash          TEXT,
    status            VARCHAR(15) DEFAULT 'pending' CHECK (status IN ('active', 'blocked', 'pending', 'expired')),
    issued_at         DATE DEFAULT CURRENT_DATE
);


INSERT INTO branch (name, region, address, phone, status) VALUES
('Mərkəz Filial', 'Bakı', 'Nizami küç. 45, Səbail', '+994124000001', 'active'),
('Gənclik Filialı', 'Bakı', 'Atatürk pr. 12, Nərimanov', '+994124000002', 'active'),
('28 May Filialı', 'Bakı', '28 May küç. 18, Nəsimi', '+994124000003', 'active'),
('Yasamal Filialı', 'Bakı', 'Həsən bəy Zərdabi pr. 78', '+994124000004', 'active'),
('Xətai Filialı', 'Bakı', 'Khojali pr. 24, Xətai', '+994124000005', 'active'),
('Sumqayıt Filialı', 'Sumqayıt', 'Sülh küç. 3-cü məhəllə', '+994186000006', 'active'),
('Gəncə Mərkəz Filialı', 'Gəncə', 'Atatürk pr. 102', '+994222000007', 'active'),
('Mingəçevir Filialı', 'Mingəçevir', 'İslam Zadə küç. 14', '+994242000008', 'active'),
('Şəki Filialı', 'Şəki', 'M.Ə.Rəsulzadə pr. 55', '+994242400009', 'active'),
('Lənkəran Filialı', 'Lənkəran', 'Koroğlu küç. 8', '+994252500010', 'active');


INSERT INTO customer (first_name, last_name, pin_code, email, phone, birth_date, status) VALUES
('Rauf', 'Əliyev', '1234567', 'rauf.aliyev@gmail.com', '+994501112233', '1990-05-15', 'active'),
('Neman', 'Aghalarov', '7654321', 'neman.aghalarov@yahoo.com', '+994559998877', '1995-08-20', 'active'),
('Elvin', 'Məmmədov', 'A1B2C3D', 'elvin.mammedov@mail.ru', '+994703334455', '1988-12-10', 'active'),
('Leyla', 'Hüseynova', 'X9Y8Z7W', 'leyla.huseynova@gmail.com', '+994504445566', '1992-03-25', 'active'),
('Kamran', 'Səfərov', 'Q1W2E3R', 'kamran.safarov@code.edu.az', '+994556667788', '1985-07-04', 'active'),
('Aysel', 'İbrahimova', 'T4Y5U6I', 'aysel.ibrahimova@outlook.com', '+994708889900', '1998-11-18', 'active'),
('Rashad', 'Guliyev', 'O7P8A9S', 'rashad.guliyev@gmail.com', '+994502223344', '1991-09-09', 'active'),
('Səbinə', 'Xəlilova', 'D0F1G2H', 'sabina.khalilova@gmail.com', '+994554443322', '1994-01-30', 'active'),
('Tural', 'Bəkirov', 'J3K4L5M', 'tural.bakirov@box.az', '+994709990011', '1989-06-12', 'active'),
('Günel', 'Rzayeva', 'N6B7V8C', 'gunel.rzayeva@gmail.com', '+994507778899', '1996-04-05', 'active'),
('Murad', 'Ağayev', 'X1Z2C3V', 'murad.aghayev@gmail.com', '+994551234567', '1987-10-14', 'active'),
('Fidan', 'Əsgərova', 'B4N5M6K', 'fidan.asgarova@gmail.com', '+994707654321', '1999-02-22', 'active'),
('Orxan', 'Vəliyev', 'L7K8J9H', 'orxan.valiyev@gmail.com', '+994509876543', '1993-08-11', 'active'),
('Nərmin', 'Süleymanova', 'G0F9D8S', 'narmin.suleymanova@gmail.com', '+994553456789', '1997-12-01', 'active'),
('Eldar', 'Namazov', 'A7S6D5F', 'eldar.namazov@gmail.com', '+994705432109', '1983-05-19', 'active'),
('Cəmilə', 'Sultanova', 'G4H3J2K', 'jamila.sultanova@gmail.com', '+994506549870', '1991-03-14', 'active'),
('Anar', 'Cəfərov', 'L1M2N3B', 'anar.jafarov@gmail.com', '+994558761234', '1986-11-28', 'active'),
('Ləmən', 'Babayeva', 'V4C5X6Z', 'laman.babayeva@gmail.com', '+994702345678', '2000-07-07', 'active'),
('Samir', 'Qasımov', 'A9S8D7F', 'samir.qasimov@gmail.com', '+994503451278', '1992-09-17', 'blocked'),
('Xəyalə', 'Məlikova', 'Q6W5E4R', 'khayala.malikova@gmail.com', '+994559873210', '1995-04-23', 'inactive'),
('Toğrul', 'Əhmədov', 'T1Y2U3I', 'toghrul.ahmadov@gmail.com', '+994501002001', '1991-01-15', 'active'),
('Şəhla', 'Kərimova', 'O4P5A6S', 'shahla.karimova@gmail.com', '+994551002002', '1993-02-20', 'active'),
('Fuad', 'Rəhimov', 'D7F8G9H', 'fuad.rahimov@gmail.com', '+994701002003', '1987-03-12', 'active'),
('Zəhra', 'Bayramova', 'J0K1L2M', 'zahra.bayramova@gmail.com', '+994501002004', '1996-04-18', 'active'),
('Elmir', 'Kazımov', 'N3B4V5C', 'elmir.kazimov@gmail.com', '+994551002005', '1994-05-22', 'active'),
('Gülər', 'Həsənli', 'X6Z7C8V', 'gular.hasanli@gmail.com', '+994701002006', '1998-06-30', 'active'),
('Vüsal', 'Mustafayev', 'B9N0M1K', 'vusal.mustafayev@gmail.com', '+994501002007', '1989-07-14', 'active'),
('Rəna', 'İsmayılova', 'L2K3J4H', 'rena.ismayilova@gmail.com', '+994551002008', '1992-08-08', 'active'),
('Cavid', 'Quliyev', 'G5F6D7S', 'javid.guliyev@gmail.com', '+994701002009', '1985-09-19', 'active'),
('Sevinc', 'Abbasova', 'A8S9D0F', 'sevinc.abbasova@gmail.com', '+994501002010', '1997-10-25', 'active'),
('Emin', 'Məhərrəmov', 'Q1W2E3T', 'emin.maharramov@gmail.com', '+994551002011', '1990-11-11', 'active'),
('Könül', 'Səlimova', 'Y4U5I6O', 'konul.salimova@gmail.com', '+994701002012', '1993-12-05', 'active'),
('Pərviz', 'Əzimli', 'P7A8S9D', 'parviz.azimli@gmail.com', '+994501002013', '1988-01-28', 'active'),
('Lalə', 'Qurbanova', 'F0G1H2J', 'lala.gurbanova@gmail.com', '+994551002014', '1995-02-14', 'active'),
('Rəşad', 'Mikayılov', 'K3L4Z5X', 'rashad.mikayilov@gmail.com', '+994701002015', '1991-03-03', 'active'),
('Kəmalə', 'Hacıyeva', 'C6V7B8N', 'kamala.hajiyeva@gmail.com', '+994501002016', '1996-04-17', 'active'),
('Nijat', 'Əfəndiyev', 'M9Q0W1E', 'nijat.afandiyev@gmail.com', '+994551002017', '1986-05-29', 'active'),
('Aytən', 'Nəsirli', 'R2T3Y4U', 'ayten.nasirli@gmail.com', '+994701002018', '1999-06-12', 'active'),
('Şahin', 'Sadıqov', 'I5O6P7A', 'shahin.sadygov@gmail.com', '+994501002019', '1992-07-24', 'active'),
('Nərgiz', 'Paşayeva', 'S8D9F0G', 'nargiz.pashayeva@gmail.com', '+994551002020', '1994-08-02', 'active'),
('İlqar', 'Talıbov', 'H1J2K3L', 'ilgar.talibov@gmail.com', '+994701002021', '1987-09-15', 'active'),
('Dilarə', 'Nəbiyeva', 'Z4X5C6V', 'dilara.nabiyeva@gmail.com', '+994501002022', '1990-10-30', 'active'),
('Rüfət', 'Seyidov', 'B7N8M9Q', 'rufat.seyidov@gmail.com', '+994551002023', '1993-11-09', 'active'),
('Zərifə', 'Mirzəyeva', 'W0E1R2T', 'zarifa.mirzayeva@gmail.com', '+994701002024', '1998-12-21', 'active'),
('Fariz', 'Zeynalov', 'Y3U4I5O', 'fariz.zeynalov@gmail.com', '+994501002025', '1989-01-07', 'active'),
('Sənubər', 'Məcidova', 'P6A7S8D', 'sanubar.majidova@gmail.com', '+994551002026', '1995-02-18', 'active'),
('Elşən', 'Yusifov', 'F9G0H1J', 'elshan.yusifov@gmail.com', '+994701002027', '1991-03-22', 'active'),
('Mədinə', 'Rəsulova', 'K2L3Z4X', 'madina.rasulova@gmail.com', '+994501002028', '1997-04-11', 'active'),
('Aydın', 'Şərifov', 'C5V6B7N', 'aydin.sharifov@gmail.com', '+994551002029', '1984-05-05', 'active'),
('Gülşən', 'Tağıyeva', 'M8Q9W0E', 'gulshan.taghiyeva@gmail.com', '+994701002030', '1996-06-16', 'active'),
('Ayaz', 'Bəşirov', 'R1T2Y3U', 'ayaz.bashirov@gmail.com', '+994501002031', '1992-07-09', 'active'),
('Pərvanə', 'Muxtarova', 'I4O5P6A', 'parvana.mukhtarova@gmail.com', '+994551002032', '1990-08-27', 'active'),
('Ramil', 'Şükürov', 'S7D8F9G', 'ramil.shukurov@gmail.com', '+994701002033', '1988-09-14', 'active'),
('Nəzakət', 'Fərəcova', 'H0J1K2L', 'nazakat.farajova@gmail.com', '+994501002034', '1995-10-03', 'active'),
('Elşad', 'Qədirov', 'Z3X4C5V', 'elshad.gadirov@gmail.com', '+994551002035', '1986-11-19', 'active'),
('Təranə', 'Cavadova', 'B6N7M8Q', 'tarana.javadova@gmail.com', '+994701002036', '1993-12-31', 'active'),
('Bəxtiyar', 'Səmədov', 'W9E0R1T', 'bakhtiyar.samadov@gmail.com', '+994501002037', '1991-01-23', 'active'),
('Ülviyyə', 'Novruzova', 'Y2U3I4O', 'ulviyya.novruzova@gmail.com', '+994551002038', '1998-02-11', 'active'),
('Teymur', 'Əsgərov', 'P5A6S7D', 'teymur.asgarov@gmail.com', '+994701002039', '1987-03-08', 'active'),
('Nigar', 'Mansurova', 'F8G9H0J', 'nigar.mansurova@gmail.com', '+994501002040', '1994-04-26', 'active'),
('Yusif', 'Orucov', 'K1L2Z3X', 'yusif.orujov@gmail.com', '+994551002041', '1992-05-13', 'active'),
('Şəbnəm', 'Verdiyeva', 'C4V5B6N', 'shabnam.verdiyeva@gmail.com', '+994701002042', '1996-06-04', 'active'),
('Rəşit', 'Xəlilov', 'M7Q8W9E', 'rashit.khalilov@gmail.com', '+994501002043', '1989-07-29', 'active'),
('Aynur', 'Mürsəlova', 'R0T1Y2U', 'aynur.mursalova@gmail.com', '+994551002044', '1995-08-17', 'active'),
('Cahangir', 'Mütəllimov', 'I3O4P5A', 'jahangir.mutallimov@gmail.com', '+994701002045', '1985-09-02', 'active'),
('Sevda', 'Babayeva', 'S6D7F8G', 'sevda.babayeva@gmail.com', '+994501002046', '1991-10-10', 'active'),
('Vaqif', 'Məmmədli', 'H9J0K1L', 'vaqif.mammadli@gmail.com', '+994551002047', '1993-11-25', 'active'),
('Nərmina', 'Quliyeva', 'Z2X3C4V', 'narmina.guliyeva@gmail.com', '+994701002048', '1997-12-14', 'active'),
('Rauf', 'İbrahimov', 'B5N6M7Q', 'rauf.ibrahimov@gmail.com', '+994501002049', '1988-01-19', 'active'),
('Xanımana', 'Həsənova', 'W8E9R0T', 'khanimana.hasanova@gmail.com', '+994551002050', '1994-02-06', 'active'),
('Vasif', 'Səfərli', 'Y1U2I3O', 'vasif.safarli@gmail.com', '+994701002051', '1990-03-31', 'active'),
('Səidə', 'Ələkbərova', 'P4A5S6D', 'saida.alakbarova@gmail.com', '+994501002052', '1996-04-15', 'active'),
('Adil', 'Rüstəmov', 'F7G8H9J', 'adil.rustamov@gmail.com', '+994551002053', '1986-05-08', 'active'),
('Maya', 'Abbaslı', 'K0L1Z2X', 'maya.abbasli@gmail.com', '+994701002054', '1999-06-20', 'active'),
('Əli', 'Kərimov', 'C3V4B5N', 'ali.karimov@gmail.com', '+994501002055', '1992-07-03', 'active'),
('Gülçin', 'Nəcəfova', 'M6Q7W8E', 'gulchin.najafova@gmail.com', '+994551002056', '1995-08-12', 'active'),
('Hikmət', 'İsmayılzadə', 'R9T0Y1U', 'hikmat.ismayilzada@gmail.com', '+994701002057', '1987-09-27', 'active'),
('Samira', 'Əhmədova', 'I2O3P4A', 'samira.ahmadova@gmail.com', '+994501002058', '1993-10-08', 'active'),
('Zaur', 'Bəylərov', 'S5D6F7G', 'zaur.baylarov@gmail.com', '+994551002059', '1989-11-16', 'blocked'),
('Mehriban', 'Qasımlı', 'H8J9K0L', 'mehriban.gasimli@gmail.com', '+994701002060', '1998-12-02', 'inactive');


INSERT INTO account (customer_id, branch_id, iban, account_type, currency, balance, status) VALUES
(1, 1, 'AZ21NABZ00000000000000000101', 'checking', 'AZN', 2450.50, 'active'),
(1, 1, 'AZ21NABZ00000000000000000102', 'credit', 'AZN', 0.00, 'active'),
(2, 1, 'AZ21NABZ00000000000000000103', 'checking', 'AZN', 1200.00, 'active'),
(2, 2, 'AZ21NABZ00000000000000000104', 'savings', 'USD', 500.00, 'active'),
(3, 2, 'AZ21NABZ00000000000000000105', 'checking', 'AZN', 3400.00, 'active'),
(4, 2, 'AZ21NABZ00000000000000000106', 'checking', 'AZN', 890.20, 'active'),
(4, 3, 'AZ21NABZ00000000000000000107', 'deposit', 'AZN', 5000.00, 'active'),
(5, 3, 'AZ21NABZ00000000000000000108', 'checking', 'AZN', 15000.00, 'active'),
(5, 3, 'AZ21NABZ00000000000000000109', 'savings', 'EUR', 2500.00, 'active'),
(6, 4, 'AZ21NABZ00000000000000000110', 'checking', 'AZN', 620.00, 'active'),
(7, 4, 'AZ21NABZ00000000000000000111', 'checking', 'AZN', 4100.00, 'active'),
(8, 4, 'AZ21NABZ00000000000000000112', 'checking', 'AZN', 950.00, 'active'),
(9, 5, 'AZ21NABZ00000000000000000113', 'checking', 'AZN', 1800.75, 'active'),
(10, 5, 'AZ21NABZ00000000000000000114', 'checking', 'AZN', 3100.00, 'active'),
(10, 5, 'AZ21NABZ00000000000000000115', 'credit', 'AZN', 0.00, 'active'),
(11, 6, 'AZ21NABZ00000000000000000116', 'checking', 'AZN', 750.00, 'active'),
(12, 6, 'AZ21NABZ00000000000000000117', 'checking', 'AZN', 2200.00, 'active'),
(13, 7, 'AZ21NABZ00000000000000000118', 'checking', 'AZN', 1350.00, 'active'),
(14, 7, 'AZ21NABZ00000000000000000119', 'checking', 'AZN', 980.00, 'active'),
(15, 8, 'AZ21NABZ00000000000000000120', 'checking', 'AZN', 5400.00, 'active'),
(16, 8, 'AZ21NABZ00000000000000000121', 'checking', 'AZN', 1100.00, 'active'),
(17, 9, 'AZ21NABZ00000000000000000122', 'checking', 'AZN', 870.00, 'active'),
(18, 9, 'AZ21NABZ00000000000000000123', 'checking', 'AZN', 300.00, 'active'),
(19, 10, 'AZ21NABZ00000000000000000124', 'checking', 'AZN', 0.00, 'blocked'),
(20, 10, 'AZ21NABZ00000000000000000125', 'checking', 'AZN', 150.00, 'closed'),
(21, 1, 'AZ21NABZ00000000000000000126', 'checking', 'AZN', 2800.00, 'active'),
(22, 1, 'AZ21NABZ00000000000000000127', 'checking', 'AZN', 1450.00, 'active'),
(23, 1, 'AZ21NABZ00000000000000000128', 'checking', 'AZN', 3200.00, 'active'),
(24, 2, 'AZ21NABZ00000000000000000129', 'checking', 'AZN', 910.00, 'active'),
(25, 2, 'AZ21NABZ00000000000000000130', 'checking', 'AZN', 1650.00, 'active'),
(26, 2, 'AZ21NABZ00000000000000000131', 'checking', 'AZN', 2100.00, 'active'),
(27, 3, 'AZ21NABZ00000000000000000132', 'checking', 'AZN', 780.00, 'active'),
(28, 3, 'AZ21NABZ00000000000000000133', 'checking', 'AZN', 4300.00, 'active'),
(29, 3, 'AZ21NABZ00000000000000000134', 'checking', 'AZN', 1900.00, 'active'),
(30, 4, 'AZ21NABZ00000000000000000135', 'checking', 'AZN', 1250.00, 'active'),
(31, 4, 'AZ21NABZ00000000000000000136', 'checking', 'AZN', 3600.00, 'active'),
(32, 4, 'AZ21NABZ00000000000000000137', 'checking', 'AZN', 820.00, 'active'),
(33, 5, 'AZ21NABZ00000000000000000138', 'checking', 'AZN', 2700.00, 'active'),
(34, 5, 'AZ21NABZ00000000000000000139', 'checking', 'AZN', 1150.00, 'active'),
(35, 5, 'AZ21NABZ00000000000000000140', 'checking', 'AZN', 4900.00, 'active'),
(36, 6, 'AZ21NABZ00000000000000000141', 'checking', 'AZN', 640.00, 'active'),
(37, 6, 'AZ21NABZ00000000000000000142', 'checking', 'AZN', 1850.00, 'active'),
(38, 6, 'AZ21NABZ00000000000000000143', 'checking', 'AZN', 2300.00, 'active'),
(39, 7, 'AZ21NABZ00000000000000000144', 'checking', 'AZN', 970.00, 'active'),
(40, 7, 'AZ21NABZ00000000000000000145', 'checking', 'AZN', 3150.00, 'active'),
(41, 7, 'AZ21NABZ00000000000000000146', 'checking', 'AZN', 1400.00, 'active'),
(42, 8, 'AZ21NABZ00000000000000000147', 'checking', 'AZN', 530.00, 'active'),
(43, 8, 'AZ21NABZ00000000000000000148', 'checking', 'AZN', 2600.00, 'active'),
(44, 8, 'AZ21NABZ00000000000000000149', 'checking', 'AZN', 1750.00, 'active'),
(45, 9, 'AZ21NABZ00000000000000000150', 'checking', 'AZN', 3800.00, 'active'),
(46, 9, 'AZ21NABZ00000000000000000151', 'checking', 'AZN', 890.00, 'active'),
(47, 9, 'AZ21NABZ00000000000000000152', 'checking', 'AZN', 1200.00, 'active'),
(48, 10, 'AZ21NABZ00000000000000000153', 'checking', 'AZN', 2950.00, 'active'),
(49, 10, 'AZ21NABZ00000000000000000154', 'checking', 'AZN', 410.00, 'active'),
(50, 10, 'AZ21NABZ00000000000000000155', 'checking', 'AZN', 1600.00, 'active'),
(51, 1, 'AZ21NABZ00000000000000000156', 'checking', 'AZN', 2250.00, 'active'),
(52, 1, 'AZ21NABZ00000000000000000157', 'checking', 'AZN', 1300.00, 'active'),
(53, 2, 'AZ21NABZ00000000000000000158', 'checking', 'AZN', 3450.00, 'active'),
(54, 2, 'AZ21NABZ00000000000000000159', 'checking', 'AZN', 720.00, 'active'),
(55, 3, 'AZ21NABZ00000000000000000160', 'checking', 'AZN', 1880.00, 'active'),
(56, 3, 'AZ21NABZ00000000000000000161', 'checking', 'AZN', 2750.00, 'active'),
(57, 4, 'AZ21NABZ00000000000000000162', 'checking', 'AZN', 990.00, 'active'),
(58, 4, 'AZ21NABZ00000000000000000163', 'checking', 'AZN', 4120.00, 'active'),
(59, 5, 'AZ21NABZ00000000000000000164', 'checking', 'AZN', 1550.00, 'active'),
(60, 5, 'AZ21NABZ00000000000000000165', 'checking', 'AZN', 2300.00, 'active'),
(61, 6, 'AZ21NABZ00000000000000000166', 'checking', 'AZN', 840.00, 'active'),
(62, 6, 'AZ21NABZ00000000000000000167', 'checking', 'AZN', 3100.00, 'active'),
(63, 7, 'AZ21NABZ00000000000000000168', 'checking', 'AZN', 1250.00, 'active'),
(64, 7, 'AZ21NABZ00000000000000000169', 'checking', 'AZN', 2650.00, 'active'),
(65, 8, 'AZ21NABZ00000000000000000170', 'checking', 'AZN', 480.00, 'active'),
(66, 8, 'AZ21NABZ00000000000000000171', 'checking', 'AZN', 1920.00, 'active'),
(67, 9, 'AZ21NABZ00000000000000000172', 'checking', 'AZN', 3300.00, 'active'),
(68, 9, 'AZ21NABZ00000000000000000173', 'checking', 'AZN', 760.00, 'active'),
(69, 10, 'AZ21NABZ00000000000000000174', 'checking', 'AZN', 1420.00, 'active'),
(70, 10, 'AZ21NABZ00000000000000000175', 'checking', 'AZN', 2890.00, 'active'),
(71, 1, 'AZ21NABZ00000000000000000176', 'checking', 'AZN', 1100.00, 'active'),
(72, 2, 'AZ21NABZ00000000000000000177', 'checking', 'AZN', 2400.00, 'active'),
(73, 3, 'AZ21NABZ00000000000000000178', 'checking', 'AZN', 3650.00, 'active'),
(74, 4, 'AZ21NABZ00000000000000000179', 'checking', 'AZN', 920.00, 'active'),
(75, 5, 'AZ21NABZ00000000000000000180', 'checking', 'AZN', 1780.00, 'active'),
(76, 6, 'AZ21NABZ00000000000000000181', 'checking', 'AZN', 2900.00, 'active'),
(77, 7, 'AZ21NABZ00000000000000000182', 'checking', 'AZN', 1340.00, 'active'),
(78, 8, 'AZ21NABZ00000000000000000183', 'checking', 'AZN', 4200.00, 'active'),
(79, 9, 'AZ21NABZ00000000000000000184', 'checking', 'AZN', 0.00, 'blocked'),
(80, 10, 'AZ21NABZ00000000000000000185', 'checking', 'AZN', 650.00, 'active'),
(3, 1, 'AZ21NABZ00000000000000000186', 'savings', 'AZN', 10000.00, 'active'),
(7, 2, 'AZ21NABZ00000000000000000187', 'deposit', 'AZN', 15000.00, 'active'),
(11, 3, 'AZ21NABZ00000000000000000188', 'savings', 'USD', 3000.00, 'active'),
(15, 4, 'AZ21NABZ00000000000000000189', 'deposit', 'AZN', 8000.00, 'active'),
(20, 5, 'AZ21NABZ00000000000000000190', 'credit', 'AZN', 0.00, 'active'),
(25, 6, 'AZ21NABZ00000000000000000191', 'savings', 'AZN', 4500.00, 'active'),
(30, 7, 'AZ21NABZ00000000000000000192', 'deposit', 'EUR', 2000.00, 'active'),
(35, 8, 'AZ21NABZ00000000000000000193', 'savings', 'AZN', 6000.00, 'active'),
(40, 9, 'AZ21NABZ00000000000000000194', 'credit', 'AZN', 0.00, 'active'),
(45, 10, 'AZ21NABZ00000000000000000195', 'deposit', 'AZN', 12000.00, 'active'),
(50, 1, 'AZ21NABZ00000000000000000196', 'savings', 'USD', 4000.00, 'active'),
(55, 2, 'AZ21NABZ00000000000000000197', 'checking', 'AZN', 1800.00, 'active'),
(60, 3, 'AZ21NABZ00000000000000000198', 'savings', 'AZN', 3500.00, 'active'),
(65, 4, 'AZ21NABZ00000000000000000199', 'deposit', 'AZN', 9500.00, 'active'),
(70, 5, 'AZ21NABZ00000000000000000200', 'checking', 'AZN', 2100.00, 'active');



INSERT INTO loan (customer_id, account_id, amount, interest_rate, term_months, start_date, end_date, status, loan_type) VALUES
(1, 1, 3000.00, 16.50, 12, '2025-09-01', '2026-09-01', 'active', 'consumer'),
(1, 2, 85000.00, 7.50, 240, '2023-01-15', '2043-01-15', 'active', 'mortgage'),
(2, 3, 15000.00, 14.00, 36, '2024-05-10', '2027-05-10', 'active', 'auto'),
(2, 4, 5000.00, 18.00, 24, '2025-01-20', '2027-01-20', 'active', 'consumer'),
(3, 5, 25000.00, 12.50, 48, '2023-11-01', '2027-11-01', 'active', 'business'),
(3, 6, 1200.00, 20.00, 6, '2025-08-01', '2026-02-01', 'closed', 'consumer'),
(4, 7, 120000.00, 8.00, 300, '2022-03-15', '2047-03-15', 'active', 'mortgage'),
(4, 8, 18000.00, 13.50, 36, '2024-08-12', '2027-08-12', 'active', 'auto'),
(5, 9, 45000.00, 11.00, 60, '2023-06-01', '2028-06-01', 'active', 'business'),
(5, 10, 2000.00, 17.50, 12, '2025-10-05', '2026-10-05', 'active', 'consumer'),

(6, 11, 6000.00, 16.00, 18, '2024-12-01', '2026-06-01', 'overdue', 'consumer'),
(6, 12, 95000.00, 7.80, 240, '2024-02-10', '2044-02-10', 'active', 'mortgage'),
(7, 13, 22000.00, 14.50, 48, '2023-09-15', '2027-09-15', 'active', 'auto'),
(7, 14, 100000.00, 10.50, 36, '2026-01-10', '2029-01-10', 'pending', 'business'),
(8, 15, 1500.00, 19.00, 12, '2025-03-01', '2026-03-01', 'closed', 'consumer'),
(8, 16, 3500.00, 18.00, 24, '2025-07-20', '2027-07-20', 'active', 'consumer'),
(9, 17, 140000.00, 7.20, 300, '2021-05-01', '2046-05-01', 'active', 'mortgage'),
(9, 18, 28000.00, 13.00, 60, '2024-11-15', '2029-11-15', 'active', 'auto'),
(10, 19, 30000.00, 12.00, 24, '2025-02-01', '2027-02-01', 'active', 'business'),
(10, 20, 800.00, 22.00, 6, '2025-12-01', '2026-06-01', 'closed', 'consumer'),

(11, 21, 4000.00, 17.00, 12, '2025-05-10', '2026-05-10', 'active', 'consumer'),
(11, 22, 110000.00, 8.20, 240, '2023-08-20', '2043-08-20', 'active', 'mortgage'),
(12, 23, 19000.00, 14.00, 36, '2024-10-01', '2027-10-01', 'active', 'auto'),
(12, 24, 60000.00, 11.50, 48, '2025-04-15', '2029-04-15', 'active', 'business'),
(13, 25, 2500.00, 18.50, 12, '2025-06-01', '2026-06-01', 'active', 'consumer'),
(13, 26, 1800.00, 19.00, 12, '2024-04-01', '2025-04-01', 'closed', 'consumer'),
(14, 27, 75000.00, 7.90, 180, '2022-11-01', '2037-11-01', 'active', 'mortgage'),
(14, 28, 32000.00, 13.20, 60, '2023-12-10', '2028-12-10', 'active', 'auto'),
(15, 29, 15000.00, 12.80, 24, '2025-08-01', '2027-08-01', 'pending', 'business'),
(15, 30, 9000.00, 16.50, 24, '2024-09-01', '2026-09-01', 'overdue', 'consumer'),

(16, 31, 5000.00, 17.50, 12, '2025-11-01', '2026-11-01', 'active', 'consumer'),
(16, 32, 130000.00, 7.40, 300, '2021-08-15', '2046-08-15', 'active', 'mortgage'),
(17, 33, 21000.00, 13.80, 48, '2024-01-20', '2028-01-20', 'active', 'auto'),
(17, 34, 80000.00, 10.80, 60, '2023-04-10', '2028-04-10', 'active', 'business'),
(18, 35, 3000.00, 18.00, 18, '2025-02-15', '2026-08-15', 'active', 'consumer'),
(18, 36, 1000.00, 21.00, 6, '2024-01-01', '2024-07-01', 'closed', 'consumer'),
(19, 37, 65000.00, 8.50, 180, '2023-05-01', '2038-05-01', 'active', 'mortgage'),
(19, 38, 16000.00, 14.20, 36, '2024-06-15', '2027-06-15', 'active', 'auto'),
(20, 39, 20000.00, 13.00, 36, '2025-09-10', '2028-09-10', 'active', 'business'),
(20, 40, 4500.00, 16.80, 12, '2025-12-01', '2026-12-01', 'active', 'consumer'),

(21, 41, 7000.00, 16.00, 24, '2024-11-01', '2026-11-01', 'active', 'consumer'),
(21, 42, 160000.00, 7.10, 300, '2020-02-01', '2045-02-01', 'active', 'mortgage'),
(22, 43, 24000.00, 13.50, 48, '2023-10-15', '2027-10-15', 'active', 'auto'),
(22, 44, 50000.00, 11.20, 36, '2025-05-01', '2028-05-01', 'active', 'business'),
(23, 45, 1200.00, 20.00, 12, '2025-01-10', '2026-01-10', 'closed', 'consumer'),
(23, 46, 6000.00, 17.20, 18, '2025-04-01', '2026-10-01', 'active', 'consumer'),
(24, 47, 90000.00, 7.70, 240, '2022-09-01', '2042-09-01', 'active', 'mortgage'),
(24, 48, 27000.00, 13.90, 60, '2024-03-20', '2029-03-20', 'active', 'auto'),
(25, 49, 35000.00, 12.20, 36, '2025-07-01', '2028-07-01', 'active', 'business'),
(25, 50, 2200.00, 18.00, 12, '2025-10-15', '2026-10-15', 'active', 'consumer'),

(26, 51, 8000.00, 15.50, 24, '2024-08-01', '2026-08-01', 'overdue', 'consumer'),
(26, 52, 105000.00, 7.60, 240, '2023-03-10', '2043-03-10', 'active', 'mortgage'),
(27, 53, 17000.00, 14.10, 36, '2024-12-01', '2027-12-01', 'active', 'auto'),
(27, 54, 70000.00, 10.90, 48, '2025-03-15', '2029-03-15', 'active', 'business'),
(28, 55, 3500.00, 17.80, 12, '2025-06-20', '2026-06-20', 'active', 'consumer'),
(28, 56, 1500.00, 19.50, 6, '2024-05-01', '2024-11-01', 'closed', 'consumer'),
(29, 57, 115000.00, 7.30, 300, '2021-12-01', '2046-12-01', 'active', 'mortgage'),
(29, 58, 30000.00, 13.10, 60, '2023-08-10', '2028-08-10', 'active', 'auto'),
(30, 59, 25000.00, 12.50, 24, '2025-11-10', '2027-11-10', 'pending', 'business'),
(30, 60, 5500.00, 16.20, 18, '2025-01-15', '2026-07-15', 'active', 'consumer'),

(31, 61, 4200.00, 17.00, 12, '2025-09-01', '2026-09-01', 'active', 'consumer'),
(31, 62, 98000.00, 7.85, 240, '2023-07-01', '2043-07-01', 'active', 'mortgage'),
(32, 63, 23000.00, 13.70, 48, '2024-04-10', '2028-04-10', 'active', 'auto'),
(32, 64, 40000.00, 11.80, 36, '2025-02-20', '2028-02-20', 'active', 'business'),
(33, 65, 1800.00, 19.00, 12, '2025-08-10', '2026-08-10', 'active', 'consumer'),
(33, 66, 2000.00, 18.00, 12, '2024-02-01', '2025-02-01', 'closed', 'consumer'),
(34, 67, 145000.00, 7.15, 300, '2020-09-15', '2045-09-15', 'active', 'mortgage'),
(34, 68, 26000.00, 13.60, 60, '2024-07-01', '2029-07-01', 'active', 'auto'),
(35, 69, 55000.00, 11.40, 48, '2025-05-10', '2029-05-10', 'active', 'business'),
(35, 70, 3000.00, 17.50, 12, '2025-12-15', '2026-12-15', 'active', 'consumer'),

(36, 71, 6500.00, 16.40, 18, '2024-10-01', '2026-04-01', 'overdue', 'consumer'),
(36, 72, 88000.00, 7.95, 180, '2022-04-01', '2037-04-01', 'active', 'mortgage'),
(37, 73, 19500.00, 14.30, 36, '2024-11-15', '2027-11-15', 'active', 'auto'),
(37, 74, 90000.00, 10.60, 60, '2025-01-20', '2030-01-20', 'active', 'business'),
(38, 75, 2700.00, 18.20, 12, '2025-04-10', '2026-04-10', 'active', 'consumer'),
(38, 76, 1100.00, 20.50, 6, '2024-06-01', '2024-12-01', 'closed', 'consumer'),
(39, 77, 125000.00, 7.35, 240, '2022-01-10', '2042-01-10', 'active', 'mortgage'),
(39, 78, 31000.00, 13.30, 60, '2023-11-01', '2028-11-01', 'active', 'auto'),
(40, 79, 18000.00, 12.90, 24, '2025-10-01', '2027-10-01', 'pending', 'business'),
(40, 80, 4000.00, 16.90, 12, '2025-07-15', '2026-07-15', 'active', 'consumer'),

(41, 81, 5200.00, 16.60, 24, '2025-03-01', '2027-03-01', 'active', 'consumer'),
(41, 82, 175000.00, 7.00, 300, '2019-11-01', '2044-11-01', 'active', 'mortgage'),
(42, 83, 20500.00, 13.90, 48, '2023-08-15', '2027-08-15', 'active', 'auto'),
(42, 84, 65000.00, 11.10, 36, '2025-06-01', '2028-06-01', 'active', 'business'),
(43, 85, 1400.00, 19.20, 12, '2025-02-01', '2026-02-01', 'closed', 'consumer'),
(43, 86, 7500.00, 16.10, 18, '2025-05-15', '2026-11-15', 'active', 'consumer'),
(44, 87, 82000.00, 8.10, 180, '2023-02-10', '2038-02-10', 'active', 'mortgage'),
(44, 88, 29000.00, 13.40, 60, '2024-05-01', '2029-05-01', 'active', 'auto'),
(45, 89, 45000.00, 12.00, 36, '2025-08-20', '2028-08-20', 'active', 'business'),
(45, 90, 2600.00, 17.90, 12, '2025-11-01', '2026-11-01', 'active', 'consumer'),

(46, 91, 9500.00, 15.80, 24, '2024-07-15', '2026-07-15', 'overdue', 'consumer'),
(46, 92, 112000.00, 7.55, 240, '2022-10-01', '2042-10-01', 'active', 'mortgage'),
(47, 93, 16500.00, 14.40, 36, '2024-09-01', '2027-09-01', 'active', 'auto'),
(47, 94, 85000.00, 10.70, 48, '2025-04-01', '2029-04-01', 'active', 'business'),
(48, 95, 3800.00, 17.60, 12, '2025-07-01', '2026-07-01', 'active', 'consumer'),
(48, 96, 1300.00, 20.00, 6, '2024-03-01', '2024-09-01', 'closed', 'consumer'),
(49, 97, 135000.00, 7.25, 300, '2021-04-15', '2046-04-15', 'active', 'mortgage'),
(49, 98, 33000.00, 12.95, 60, '2023-10-01', '2028-10-01', 'active', 'auto'),
(50, 99, 22000.00, 12.60, 24, '2025-12-01', '2027-12-01', 'pending', 'business'),
(50, 100, 4800.00, 16.70, 18, '2025-02-10', '2026-08-10', 'active', 'consumer'),

(1, 3, 3200.00, 16.30, 12, '2025-08-15', '2026-08-15', 'active', 'consumer'),
(2, 5, 92000.00, 7.65, 240, '2023-04-01', '2043-04-01', 'active', 'mortgage'),
(3, 7, 14000.00, 14.20, 36, '2024-06-01', '2027-06-01', 'active', 'auto'),
(4, 9, 38000.00, 11.90, 36, '2025-01-15', '2028-01-15', 'active', 'business'),
(5, 11, 2100.00, 18.10, 12, '2025-09-20', '2026-09-20', 'active', 'consumer'),
(6, 13, 1600.00, 19.20, 6, '2024-08-01', '2025-02-01', 'closed', 'consumer'),
(7, 15, 118000.00, 7.45, 300, '2021-06-10', '2046-06-10', 'active', 'mortgage'),
(8, 17, 24500.00, 13.75, 48, '2024-02-15', '2028-02-15', 'active', 'auto'),
(9, 19, 72000.00, 10.85, 48, '2025-03-01', '2029-03-01', 'active', 'business'),
(10, 21, 3100.00, 17.40, 12, '2025-10-10', '2026-10-10', 'active', 'consumer'),

(11, 23, 7200.00, 16.10, 24, '2024-09-15', '2026-09-15', 'overdue', 'consumer'),
(12, 25, 108000.00, 7.75, 240, '2022-12-01', '2042-12-01', 'active', 'mortgage'),
(13, 27, 18500.00, 14.05, 36, '2024-08-20', '2027-08-20', 'active', 'auto'),
(14, 29, 62000.00, 11.30, 36, '2025-05-15', '2028-05-15', 'active', 'business'),
(15, 31, 2900.00, 17.80, 12, '2025-04-01', '2026-04-01', 'active', 'consumer'),
(16, 33, 1400.00, 20.10, 6, '2024-04-15', '2024-10-15', 'closed', 'consumer'),
(17, 35, 128000.00, 7.30, 240, '2022-02-01', '2042-02-01', 'active', 'mortgage'),
(18, 37, 27500.00, 13.45, 60, '2023-09-10', '2028-09-10', 'active', 'auto'),
(19, 39, 42000.00, 12.10, 36, '2025-07-20', '2028-07-20', 'active', 'business'),
(20, 41, 2300.00, 18.20, 12, '2025-11-15', '2026-11-15', 'active', 'consumer'),

(21, 43, 8800.00, 15.90, 24, '2024-06-01', '2026-06-01', 'overdue', 'consumer'),
(22, 45, 114000.00, 7.60, 240, '2023-01-20', '2043-01-20', 'active', 'mortgage'),
(23, 47, 15500.00, 14.25, 36, '2024-10-10', '2027-10-10', 'active', 'auto'),
(24, 49, 88000.00, 10.65, 48, '2025-02-01', '2029-02-01', 'active', 'business'),
(25, 51, 3900.00, 17.50, 12, '2025-06-15', '2026-06-15', 'active', 'consumer'),
(26, 53, 1250.00, 20.30, 6, '2024-02-10', '2024-08-10', 'closed', 'consumer'),
(27, 55, 132000.00, 7.20, 300, '2021-03-01', '2046-03-01', 'active', 'mortgage'),
(28, 57, 34000.00, 12.85, 60, '2023-11-20', '2028-11-20', 'active', 'auto'),
(29, 59, 21000.00, 12.70, 24, '2025-10-20', '2027-10-20', 'pending', 'business'),
(30, 61, 4600.00, 16.80, 18, '2025-03-10', '2026-09-10', 'active', 'consumer'),

(31, 63, 5100.00, 16.50, 24, '2025-02-01', '2027-02-01', 'active', 'consumer'),
(32, 65, 170000.00, 7.05, 300, '2019-10-15', '2044-10-15', 'active', 'mortgage'),
(33, 67, 21500.00, 13.80, 48, '2023-07-01', '2027-07-01', 'active', 'auto'),
(34, 69, 68000.00, 11.05, 36, '2025-05-20', '2028-05-20', 'active', 'business'),
(35, 71, 1350.00, 19.30, 12, '2025-01-15', '2026-01-15', 'closed', 'consumer'),
(36, 73, 7800.00, 16.00, 18, '2025-04-20', '2026-10-20', 'active', 'consumer'),
(37, 75, 84000.00, 8.05, 180, '2023-03-15', '2038-03-15', 'active', 'mortgage'),
(38, 77, 29500.00, 13.35, 60, '2024-04-10', '2029-04-10', 'active', 'auto'),
(39, 79, 48000.00, 11.95, 36, '2025-07-10', '2028-07-10', 'active', 'business'),
(40, 81, 2700.00, 17.85, 12, '2025-10-25', '2026-10-25', 'active', 'consumer'),

(41, 83, 9200.00, 15.75, 24, '2024-08-10', '2026-08-10', 'overdue', 'consumer'),
(42, 85, 116000.00, 7.50, 240, '2022-09-15', '2042-09-15', 'active', 'mortgage'),
(43, 87, 17200.00, 14.35, 36, '2024-10-01', '2027-10-01', 'active', 'auto'),
(44, 89, 87000.00, 10.60, 48, '2025-03-25', '2029-03-25', 'active', 'business'),
(45, 91, 3700.00, 17.70, 12, '2025-06-10', '2026-06-10', 'active', 'consumer'),
(46, 93, 1350.00, 19.80, 6, '2024-02-15', '2024-08-15', 'closed', 'consumer'),
(47, 95, 138000.00, 7.20, 300, '2021-03-20', '2046-03-20', 'active', 'mortgage'),
(48, 97, 32500.00, 13.00, 60, '2023-09-01', '2028-09-01', 'active', 'auto'),
(49, 99, 23500.00, 12.55, 24, '2025-11-20', '2027-11-20', 'pending', 'business'),
(50, 2, 4900.00, 16.65, 18, '2025-01-25', '2026-07-25', 'active', 'consumer');

TRUNCATE TABLE loan_schedule, loan RESTART IDENTITY CASCADE;

SELECT COUNT(*) FROM loan;


INSERT INTO card (account_id, customer_id, card_number, card_type, payment_system, expiry_date, cvv_hash, status, issued_at) VALUES
(1, 1, '4169730000000001', 'debit', 'Visa', '2028-12-31', 'hash_cvv_val_001', 'active', '2024-01-15'),
(2, 1, '5213450000000002', 'credit', 'Mastercard', '2027-10-31', 'hash_cvv_val_002', 'active', '2023-11-01'),
(3, 2, '4169730000000003', 'debit', 'Visa', '2026-05-31', 'hash_cvv_val_003', 'active', '2022-05-10'),
(4, 2, '5213450000000004', 'debit', 'Mastercard', '2029-01-31', 'hash_cvv_val_004', 'active', '2025-01-20'),
(5, 3, '4169730000000005', 'debit', 'Express', '2027-08-31', 'hash_cvv_val_005', 'blocked', '2023-08-15'),
(6, 3, '5213450000000006', 'credit', 'Mastercard', '2028-03-31', 'hash_cvv_val_006', 'active', '2024-03-10'),
(7, 4, '4169730000000007', 'debit', 'Visa', '2026-11-30', 'hash_cvv_val_007', 'expired', '2021-11-01'),
(8, 4, '5213450000000008', 'debit', 'Mastercard', '2029-06-30', 'hash_cvv_val_008', 'active', '2025-06-01'),
(9, 5, '4169730000000009', 'credit', 'Express', '2028-09-30', 'hash_cvv_val_009', 'pending', '2025-09-10'),
(10, 5, '5213450000000010', 'debit', 'Visa', '2027-04-30', 'hash_cvv_val_010', 'active', '2023-04-20'),
(11, 6, '4169730000000011', 'debit', 'Visa', '2028-01-31', 'hash_cvv_val_011', 'active', '2024-01-11'),
(12, 6, '5213450000000012', 'credit', 'Mastercard', '2027-02-28', 'hash_cvv_val_012', 'active', '2023-02-12'),
(13, 7, '4169730000000013', 'debit', 'Express', '2029-03-31', 'hash_cvv_val_013', 'active', '2025-03-13'),
(14, 7, '5213450000000014', 'credit', 'Visa', '2026-04-30', 'hash_cvv_val_014', 'blocked', '2022-04-14'),
(15, 8, '4169730000000015', 'debit', 'Mastercard', '2028-05-31', 'hash_cvv_val_015', 'active', '2024-05-15'),
(16, 8, '5213450000000016', 'debit', 'Visa', '2027-06-30', 'hash_cvv_val_016', 'active', '2023-06-16'),
(17, 9, '4169730000000017', 'credit', 'Mastercard', '2029-07-31', 'hash_cvv_val_017', 'active', '2025-07-17'),
(18, 9, '5213450000000018', 'debit', 'Express', '2026-08-31', 'hash_cvv_val_018', 'expired', '2021-08-18'),
(19, 10, '4169730000000019', 'debit', 'Visa', '2028-09-30', 'hash_cvv_val_019', 'active', '2024-09-19'),
(20, 10, '5213450000000020', 'credit', 'Mastercard', '2027-10-31', 'hash_cvv_val_020', 'pending', '2025-10-20'),
(21, 11, '4169730000000021', 'debit', 'Visa', '2028-11-30', 'hash_cvv_val_021', 'active', '2024-11-21'),
(22, 11, '5213450000000022', 'debit', 'Express', '2029-12-31', 'hash_cvv_val_022', 'active', '2025-12-22'),
(23, 12, '4169730000000023', 'credit', 'Mastercard', '2027-01-31', 'hash_cvv_val_023', 'active', '2023-01-23'),
(24, 12, '5213450000000024', 'debit', 'Visa', '2026-02-28', 'hash_cvv_val_024', 'blocked', '2022-02-24'),
(25, 13, '4169730000000025', 'debit', 'Mastercard', '2028-03-31', 'hash_cvv_val_025', 'active', '2024-03-25'),
(26, 13, '5213450000000026', 'credit', 'Visa', '2029-04-30', 'hash_cvv_val_026', 'active', '2025-04-26'),
(27, 14, '4169730000000027', 'debit', 'Express', '2027-05-31', 'hash_cvv_val_027', 'active', '2023-05-27'),
(28, 14, '5213450000000028', 'debit', 'Mastercard', '2026-06-30', 'hash_cvv_val_028', 'expired', '2021-06-28'),
(29, 15, '4169730000000029', 'credit', 'Visa', '2028-07-31', 'hash_cvv_val_029', 'active', '2024-07-29'),
(30, 15, '5213450000000030', 'debit', 'Mastercard', '2029-08-31', 'hash_cvv_val_030', 'pending', '2025-08-30'),
(31, 16, '4169730000000031', 'debit', 'Visa', '2028-01-15', 'hash_cvv_val_031', 'active', '2024-01-15'),
(32, 16, '5213450000000032', 'credit', 'Mastercard', '2027-02-15', 'hash_cvv_val_032', 'active', '2023-02-15'),
(33, 17, '4169730000000033', 'debit', 'Express', '2029-03-15', 'hash_cvv_val_033', 'active', '2025-03-15'),
(34, 17, '5213450000000034', 'credit', 'Visa', '2026-04-15', 'hash_cvv_val_034', 'blocked', '2022-04-15'),
(35, 18, '4169730000000035', 'debit', 'Mastercard', '2028-05-15', 'hash_cvv_val_035', 'active', '2024-05-15'),
(36, 18, '5213450000000036', 'debit', 'Visa', '2027-06-15', 'hash_cvv_val_036', 'active', '2023-06-15'),
(37, 19, '4169730000000037', 'credit', 'Mastercard', '2029-07-15', 'hash_cvv_val_037', 'active', '2025-07-15'),
(38, 19, '5213450000000038', 'debit', 'Express', '2026-08-15', 'hash_cvv_val_038', 'expired', '2021-08-15'),
(39, 20, '4169730000000039', 'debit', 'Visa', '2028-09-15', 'hash_cvv_val_039', 'active', '2024-09-15'),
(40, 20, '5213450000000040', 'credit', 'Mastercard', '2027-10-15', 'hash_cvv_val_040', 'pending', '2025-10-15'),
(41, 21, '4169730000000041', 'debit', 'Visa', '2028-11-15', 'hash_cvv_val_041', 'active', '2024-11-15'),
(42, 21, '5213450000000042', 'debit', 'Express', '2029-12-15', 'hash_cvv_val_042', 'active', '2025-12-15'),
(43, 22, '4169730000000043', 'credit', 'Mastercard', '2027-01-15', 'hash_cvv_val_043', 'active', '2023-01-15'),
(44, 22, '5213450000000044', 'debit', 'Visa', '2026-02-15', 'hash_cvv_val_044', 'blocked', '2022-02-15'),
(45, 23, '4169730000000045', 'debit', 'Mastercard', '2028-03-15', 'hash_cvv_val_045', 'active', '2024-03-15'),
(46, 23, '5213450000000046', 'credit', 'Visa', '2029-04-15', 'hash_cvv_val_046', 'active', '2025-04-15'),
(47, 24, '4169730000000047', 'debit', 'Express', '2027-05-15', 'hash_cvv_val_047', 'active', '2023-05-15'),
(48, 24, '5213450000000048', 'debit', 'Mastercard', '2026-06-15', 'hash_cvv_val_048', 'expired', '2021-06-15'),
(49, 25, '4169730000000049', 'credit', 'Visa', '2028-07-15', 'hash_cvv_val_049', 'active', '2024-07-15'),
(50, 25, '5213450000000050', 'debit', 'Mastercard', '2029-08-15', 'hash_cvv_val_050', 'pending', '2025-08-15'),
(51, 26, '4169730000000051', 'debit', 'Visa', '2028-01-20', 'hash_cvv_val_051', 'active', '2024-01-20'),
(52, 26, '5213450000000052', 'credit', 'Mastercard', '2027-02-20', 'hash_cvv_val_052', 'active', '2023-02-20'),
(53, 27, '4169730000000053', 'debit', 'Express', '2029-03-20', 'hash_cvv_val_053', 'active', '2025-03-20'),
(54, 27, '5213450000000054', 'credit', 'Visa', '2026-04-20', 'hash_cvv_val_054', 'blocked', '2022-04-20'),
(55, 28, '4169730000000055', 'debit', 'Mastercard', '2028-05-20', 'hash_cvv_val_055', 'active', '2024-05-20'),
(56, 28, '5213450000000056', 'debit', 'Visa', '2027-06-20', 'hash_cvv_val_056', 'active', '2023-06-20'),
(57, 29, '4169730000000057', 'credit', 'Mastercard', '2029-07-20', 'hash_cvv_val_057', 'active', '2025-07-20'),
(58, 29, '5213450000000058', 'debit', 'Express', '2026-08-20', 'hash_cvv_val_058', 'expired', '2021-08-20'),
(59, 30, '4169730000000059', 'debit', 'Visa', '2028-09-20', 'hash_cvv_val_059', 'active', '2024-09-20'),
(60, 30, '5213450000000060', 'credit', 'Mastercard', '2027-10-20', 'hash_cvv_val_060', 'pending', '2025-10-20'),
(61, 31, '4169730000000061', 'debit', 'Visa', '2028-11-20', 'hash_cvv_val_061', 'active', '2024-11-20'),
(62, 31, '5213450000000062', 'debit', 'Express', '2029-12-20', 'hash_cvv_val_062', 'active', '2025-12-20'),
(63, 32, '4169730000000063', 'credit', 'Mastercard', '2027-01-20', 'hash_cvv_val_063', 'active', '2023-01-20'),
(64, 32, '5213450000000064', 'debit', 'Visa', '2026-02-20', 'hash_cvv_val_064', 'blocked', '2022-02-20'),
(65, 33, '4169730000000065', 'debit', 'Mastercard', '2028-03-20', 'hash_cvv_val_065', 'active', '2024-03-20'),
(66, 33, '5213450000000066', 'credit', 'Visa', '2029-04-20', 'hash_cvv_val_066', 'active', '2025-04-20'),
(67, 34, '4169730000000067', 'debit', 'Express', '2027-05-20', 'hash_cvv_val_067', 'active', '2023-05-20'),
(68, 34, '5213450000000068', 'debit', 'Mastercard', '2026-06-20', 'hash_cvv_val_068', 'expired', '2021-06-20'),
(69, 35, '4169730000000069', 'credit', 'Visa', '2028-07-20', 'hash_cvv_val_069', 'active', '2024-07-20'),
(70, 35, '5213450000000070', 'debit', 'Mastercard', '2029-08-20', 'hash_cvv_val_070', 'pending', '2025-08-20'),
(71, 36, '4169730000000071', 'debit', 'Visa', '2028-01-25', 'hash_cvv_val_071', 'active', '2024-01-25'),
(72, 36, '5213450000000072', 'credit', 'Mastercard', '2027-02-25', 'hash_cvv_val_072', 'active', '2023-02-25'),
(73, 37, '4169730000000073', 'debit', 'Express', '2029-03-25', 'hash_cvv_val_073', 'active', '2025-03-25'),
(74, 37, '5213450000000074', 'credit', 'Visa', '2026-04-25', 'hash_cvv_val_074', 'blocked', '2022-04-25'),
(75, 38, '4169730000000075', 'debit', 'Mastercard', '2028-05-25', 'hash_cvv_val_075', 'active', '2024-05-25'),
(76, 38, '5213450000000076', 'debit', 'Visa', '2027-06-25', 'hash_cvv_val_076', 'active', '2023-06-25'),
(77, 39, '4169730000000077', 'credit', 'Mastercard', '2029-07-25', 'hash_cvv_val_077', 'active', '2025-07-25'),
(78, 39, '5213450000000078', 'debit', 'Express', '2026-08-25', 'hash_cvv_val_078', 'expired', '2021-08-25'),
(79, 40, '4169730000000079', 'debit', 'Visa', '2028-09-25', 'hash_cvv_val_079', 'active', '2024-09-25'),
(80, 40, '5213450000000080', 'credit', 'Mastercard', '2027-10-25', 'hash_cvv_val_080', 'pending', '2025-10-25'),
(81, 41, '4169730000000081', 'debit', 'Visa', '2028-11-25', 'hash_cvv_val_081', 'active', '2024-11-25'),
(82, 41, '5213450000000082', 'debit', 'Express', '2029-12-25', 'hash_cvv_val_082', 'active', '2025-12-25'),
(83, 42, '4169730000000083', 'credit', 'Mastercard', '2027-01-25', 'hash_cvv_val_083', 'active', '2023-01-25'),
(84, 42, '5213450000000084', 'debit', 'Visa', '2026-02-25', 'hash_cvv_val_084', 'blocked', '2022-02-25'),
(85, 43, '4169730000000085', 'debit', 'Mastercard', '2028-03-25', 'hash_cvv_val_085', 'active', '2024-03-25'),
(86, 43, '5213450000000086', 'credit', 'Visa', '2029-04-25', 'hash_cvv_val_086', 'active', '2025-04-25'),
(87, 44, '4169730000000087', 'debit', 'Express', '2027-05-25', 'hash_cvv_val_087', 'active', '2023-05-25'),
(88, 44, '5213450000000088', 'debit', 'Mastercard', '2026-06-25', 'hash_cvv_val_088', 'expired', '2021-06-25'),
(89, 45, '4169730000000089', 'credit', 'Visa', '2028-07-25', 'hash_cvv_val_089', 'active', '2024-07-25'),
(90, 45, '5213450000000090', 'debit', 'Mastercard', '2029-08-25', 'hash_cvv_val_090', 'pending', '2025-08-25'),
(91, 46, '4169730000000091', 'debit', 'Visa', '2028-01-30', 'hash_cvv_val_091', 'active', '2024-01-30'),
(92, 46, '5213450000000092', 'credit', 'Mastercard', '2027-02-28', 'hash_cvv_val_092', 'active', '2023-02-28'),
(93, 47, '4169730000000093', 'debit', 'Express', '2029-03-30', 'hash_cvv_val_093', 'active', '2025-03-30'),
(94, 47, '5213450000000094', 'credit', 'Visa', '2026-04-30', 'hash_cvv_val_094', 'blocked', '2022-04-30'),
(95, 48, '4169730000000095', 'debit', 'Mastercard', '2028-05-30', 'hash_cvv_val_095', 'active', '2024-05-30'),
(96, 48, '5213450000000096', 'debit', 'Visa', '2027-06-30', 'hash_cvv_val_096', 'active', '2023-06-30'),
(97, 49, '4169730000000097', 'credit', 'Mastercard', '2029-07-30', 'hash_cvv_val_097', 'active', '2025-07-30'),
(98, 49, '5213450000000098', 'debit', 'Express', '2026-08-30', 'hash_cvv_val_098', 'expired', '2021-08-30'),
(99, 50, '4169730000000099', 'debit', 'Visa', '2028-09-30', 'hash_cvv_val_099', 'active', '2024-09-30'),
(100, 50, '5213450000000100', 'credit', 'Mastercard', '2027-10-30', 'hash_cvv_val_100', 'pending', '2025-10-30');


UPDATE account SET balance = 50000.00;


TRUNCATE TABLE transaction RESTART IDENTITY CASCADE;

INSERT INTO transaction (sender_account_id, receiver_account_id, amount, currency, transaction_type) VALUES
(1, 2, 45.00, 'AZN', 'internal_transfer'),
(2, 5, 120.00, 'AZN', 'internal_transfer'),
(3, 4, 300.00, 'AZN', 'loan_payment'),
(5, 6, 1500.00, 'AZN', 'internal_transfer'),
(7, 1, 200.00, 'AZN', 'internal_transfer'),
(8, 9, 450.00, 'AZN', 'internal_transfer'),
(10, 11, 1200.00, 'AZN', 'internal_transfer'),
(12, 3, 30.50, 'AZN', 'internal_transfer'),
(13, 13, 180.00, 'AZN', 'loan_payment'),
(14, 15, 800.00, 'AZN', 'internal_transfer'),
(15, 16, 250.00, 'AZN', 'internal_transfer'),
(17, NULL, 50.00, 'AZN', 'withdrawal'),
(18, 19, 90.00, 'AZN', 'internal_transfer'),
(20, 2, 15.00, 'AZN', 'internal_transfer'),
(21, 41, 350.00, 'AZN', 'loan_payment'),
(22, 23, 600.00, 'AZN', 'internal_transfer'),
(NULL, 24, 2500.00, 'AZN', 'deposit'),
(25, NULL, 100.00, 'AZN', 'withdrawal'),
(26, 27, 310.00, 'AZN', 'internal_transfer'),
(28, 4, 85.20, 'AZN', 'internal_transfer'),
(29, 29, 220.00, 'AZN', 'loan_payment'),
(30, 31, 150.00, 'AZN', 'internal_transfer'),
(31, 32, 1100.00, 'AZN', 'internal_transfer'),
(33, NULL, 300.00, 'AZN', 'withdrawal'),
(34, 35, 75.00, 'AZN', 'internal_transfer'),
(36, 1, 40.00, 'AZN', 'internal_transfer'),
(37, 37, 500.00, 'AZN', 'loan_payment'),
(38, 39, 430.00, 'AZN', 'internal_transfer'),
(NULL, 40, 1900.00, 'AZN', 'deposit'),
(41, 41, 450.00, 'AZN', 'loan_payment'),
(42, 42, 1200.00, 'AZN', 'loan_payment'),
(43, NULL, 60.00, 'AZN', 'withdrawal'),
(44, 45, 180.00, 'AZN', 'internal_transfer'),
(45, 2, 95.00, 'AZN', 'internal_transfer'),
(1, 2, 500.00, 'AZN', 'internal_transfer'),
(3, 4, 300.00, 'AZN', 'loan_payment'),
(NULL, 5, 700.00, 'AZN', 'deposit'),
(6, NULL, 150.00, 'AZN', 'withdrawal'),
(7, 8, 220.00, 'AZN', 'internal_transfer'),
(9, 3, 110.00, 'AZN', 'internal_transfer'),
(10, 10, 260.00, 'AZN', 'loan_payment'),
(11, 12, 850.00, 'AZN', 'internal_transfer'),
(12, 13, 3000.00, 'AZN', 'internal_transfer'),
(14, NULL, 400.00, 'AZN', 'withdrawal'),
(15, 15, 190.00, 'AZN', 'loan_payment'),
(16, 17, 65.00, 'AZN', 'internal_transfer'),
(18, 5, 25.00, 'AZN', 'internal_transfer'),
(19, 20, 140.00, 'AZN', 'internal_transfer'),
(21, 21, 100.00, 'AZN', 'loan_payment'),
(NULL, 22, 500.00, 'AZN', 'deposit'),
(23, NULL, 80.00, 'AZN', 'withdrawal'),
(24, 25, 950.00, 'AZN', 'internal_transfer'),
(26, 1, 12.50, 'AZN', 'internal_transfer'),
(27, 27, 400.00, 'AZN', 'loan_payment'),
(28, 29, 330.00, 'AZN', 'internal_transfer'),
(29, 30, 1250.00, 'AZN', 'internal_transfer'),
(31, NULL, 250.00, 'AZN', 'withdrawal'),
(32, 33, 175.00, 'AZN', 'internal_transfer'),
(34, 2, 55.00, 'AZN', 'internal_transfer'),
(35, 35, 280.00, 'AZN', 'loan_payment'),
(36, 37, 620.00, 'AZN', 'internal_transfer'),
(NULL, 38, 2100.00, 'AZN', 'deposit'),
(39, NULL, 120.00, 'AZN', 'withdrawal'),
(40, 41, 150.00, 'AZN', 'internal_transfer'),
(42, 42, 1200.00, 'AZN', 'loan_payment'),
(43, 3, 70.00, 'AZN', 'internal_transfer'),
(44, 45, 310.00, 'AZN', 'internal_transfer'),
(NULL, 1, 1600.00, 'AZN', 'deposit'),
(2, NULL, 90.00, 'AZN', 'withdrawal'),
(3, 3, 300.00, 'AZN', 'loan_payment'),
(4, 5, 210.00, 'AZN', 'internal_transfer'),
(6, 1, 48.00, 'AZN', 'internal_transfer'),
(7, 8, 540.00, 'AZN', 'internal_transfer'),
(NULL, 9, 950.00, 'AZN', 'deposit'),
(10, NULL, 180.00, 'AZN', 'withdrawal'),
(11, 11, 320.00, 'AZN', 'loan_payment'),
(12, 13, 115.00, 'AZN', 'internal_transfer'),
(14, 4, 33.00, 'AZN', 'internal_transfer'),
(15, 16, 470.00, 'AZN', 'internal_transfer'),
(NULL, 17, 1800.00, 'AZN', 'deposit'),
(18, NULL, 220.00, 'AZN', 'withdrawal'),
(19, 19, 150.00, 'AZN', 'loan_payment'),
(20, 21, 280.00, 'AZN', 'internal_transfer'),
(22, 2, 105.00, 'AZN', 'internal_transfer'),
(23, 24, 730.00, 'AZN', 'internal_transfer'),
(NULL, 25, 2400.00, 'AZN', 'deposit'),
(26, NULL, 350.00, 'AZN', 'withdrawal'),
(27, 27, 400.00, 'AZN', 'loan_payment'),
(28, 29, 190.00, 'AZN', 'internal_transfer'),
(30, 5, 62.00, 'AZN', 'internal_transfer'),
(31, 32, 820.00, 'AZN', 'internal_transfer'),
(NULL, 33, 1350.00, 'AZN', 'deposit'),
(34, NULL, 140.00, 'AZN', 'withdrawal'),
(35, 35, 280.00, 'AZN', 'loan_payment'),
(36, 37, 260.00, 'AZN', 'internal_transfer'),
(38, 1, 22.00, 'AZN', 'internal_transfer'),
(39, 40, 510.00, 'AZN', 'internal_transfer'),
(NULL, 41, 1000.00, 'AZN', 'deposit'),
(42, 42, 1200.00, 'AZN', 'loan_payment');



SELECT 
    c.customer_id,
    c.first_name,
    c.last_name,
    a.account_id,
    a.balance,
    SUM(t.amount) AS total_withdrawn
FROM customer c
JOIN account a ON c.customer_id = a.customer_id
JOIN transaction t ON a.account_id = t.sender_account_id
WHERE t.transaction_type IN ('withdrawal', 'internal_transfer')
GROUP BY c.customer_id, c.first_name, c.last_name, a.account_id, a.balance order by total_withdrawn desc;

SELECT 
    -- Customer & Branch
    c.customer_id,
    c.first_name || ' ' || c.last_name AS customer_name,
    c.pin_code,
    c.status AS customer_status,
    b.name AS branch_name,
    b.region AS branch_region,

    a.account_id,
    a.iban,
    a.account_type,
    a.currency AS account_currency,
    a.balance AS account_balance,

    l.loan_id,
    l.amount AS loan_amount,
    l.interest_rate,
    l.term_months,
    l.status AS loan_status,
    l.loan_type,
    ls.schedule_id,
    ls.month_number,
    ls.payment_date AS schedule_payment_date,
    ls.total_payment AS schedule_total_payment,
    ls.remaining_balance AS schedule_remaining_balance,
    ls.status AS schedule_status,

    p.penalty_id,
    COALESCE(p.overdue_days, 0) AS overdue_days,
    COALESCE(p.penalty_amount, 0) AS penalty_amount,
    p.is_paid AS penalty_is_paid,

    cd.card_id,
    cd.card_number,
    cd.card_type,
    cd.payment_system,
    cd.status AS card_status,

    t.transaction_id,
    t.amount AS transaction_amount,
    t.transaction_type,
    t.status AS transaction_status,
    t.transaction_date

FROM customer c
LEFT JOIN branch b ON b.branch_id = (
    SELECT branch_id FROM account WHERE customer_id = c.customer_id LIMIT 1
)
LEFT JOIN account a ON c.customer_id = a.customer_id
LEFT JOIN card cd ON a.account_id = cd.account_id
LEFT JOIN loan l ON c.customer_id = l.customer_id
LEFT JOIN loan_schedule ls ON l.loan_id = ls.loan_id
LEFT JOIN penalty p ON ls.schedule_id = p.schedule_id
LEFT JOIN transaction t ON a.account_id = t.sender_account_id OR a.account_id = t.receiver_account_id;


SELECT 
    c.customer_id,
    c.first_name || ' ' || c.last_name AS customer_name,
    c.pin_code,
    c.status AS customer_status,
    b.name AS branch_name,
    b.region AS branch_region,
    a.account_id,
    a.iban,
    a.account_type,
    a.balance AS account_balance
FROM customer c
LEFT JOIN account a ON c.customer_id = a.customer_id
LEFT JOIN branch b ON a.branch_id = b.branch_id;

SELECT 
    l.loan_id,
    l.customer_id,
    l.amount AS loan_amount,
    l.interest_rate,
    l.term_months,
    l.status AS loan_status,
    l.loan_type,
    ls.schedule_id,
    ls.month_number,
    ls.payment_date AS schedule_payment_date,
    ls.total_payment AS schedule_total_payment,
    ls.remaining_balance AS schedule_remaining_balance,
    ls.status AS schedule_status,
    COALESCE(p.overdue_days, 0) AS overdue_days,
    COALESCE(p.penalty_amount, 0) AS penalty_amount
FROM loan l
LEFT JOIN loan_schedule ls ON l.loan_id = ls.loan_id
LEFT JOIN penalty p ON ls.schedule_id = p.schedule_id;

SELECT 
    transaction_id,
    sender_account_id,
    receiver_account_id,
    amount AS transaction_amount,
    currency,
    transaction_type,
    status AS transaction_status,
    transaction_date
FROM transaction;