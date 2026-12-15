# SeatLock

Giao thức đặt cọc cam kết tham dự bằng USDC trên Arc. Người tham dự cọc một khoản nhỏ để giữ chỗ cho sự kiện miễn phí, workshop, hackathon hoặc lịch hẹn. Có mặt và check-in thì nhận lại 100% cọc (kèm phần thưởng chia từ cọc của người vắng nếu ban tổ chức chọn chế độ này). Hủy trước hạn cũng nhận lại 100%.

Built with [Arc Studio](https://studio.arc.io)

## Tính năng

- Ban tổ chức tạo sự kiện với mức cọc, số ghế, hạn hủy miễn phí và cách xử lý tiền cọc của người vắng mặt (chia cho người đến, bù chi phí ban tổ chức, hoặc chuyển về quỹ từ thiện). Quy tắc được khóa ngay khi tạo.
- Người tham dự cọc USDC chỉ với một giao dịch (ký permit rồi gửi). Hủy trước hạn nhận lại 100% và người đầu danh sách chờ tự động có chỗ.
- Check-in tại cửa bằng mã QR đổi mỗi 15 giây, máy lễ tân quét bằng trình duyệt và cấp biên lai chữ ký số cho khách.
- Ban tổ chức chốt danh sách có mặt lên chuỗi. Người đến tự rút cọc, người bị bỏ sót vẫn rút được bằng biên lai trong 48 giờ.
- Không ai (kể cả ban tổ chức) rút được quỹ cọc. Nếu ban tổ chức không chốt danh sách trong 48 giờ sau khi sự kiện kết thúc, mọi người tự rút 100% về ví.
- Giá gas và tiền cọc đều là USDC trên Arc, không cần token nào khác.

## Công nghệ

- Arc Testnet và USDC (Circle), faucet của Circle để lấy USDC thử nghiệm
- Solidity 0.8.28 + Foundry, OpenZeppelin 5
- React 18, Vite, TypeScript, Tailwind CSS
- wagmi v2, viem v2, ConnectKit

## Phát triển

Yêu cầu: [Bun](https://bun.sh), [Foundry](https://book.getfoundry.sh).

```bash
bun install
forge install foundry-rs/forge-std --no-git   # thư viện test, cài một lần
bun run dev
```

### Biến môi trường

| Tên | Mục đích |
| --- | --- |
| `VITE_FACTORY_ADDRESS` | Địa chỉ hợp đồng `EventFactory` đã triển khai trên Arc Testnet. Sao chép `.env.example` thành `.env` rồi điền. |

`RPC_PROXY_BASE_URL`, `RPC_PROXY_TOKEN` và `RPC_PROXY_CHAINS` do Arc Studio cấp (tùy chọn khi chạy ngoài Arc Studio), ứng dụng web này không dùng chúng.

Bản thử nghiệm trên Arc Testnet: `EventFactory` tại `0x4e4d3465e83c812684e4a31726faa4d475c3e41d`. Ví owner của bản này do nền tảng quản lý và phí giao thức đang tắt. Muốn tự làm chủ, hãy triển khai bản của bạn như dưới đây.

### Triển khai hợp đồng

Đặt `USDC_ADDRESS`, `OWNER`, `TREASURY` (có thể để trống để tắt phí giao thức) và `FEE_BPS`, rồi chạy script trong `contracts/script/DeploySeatLock.s.sol` bằng `forge script` với keystore mã hóa của bạn. Địa chỉ USDC trên Arc lấy từ tài liệu Arc. Sau đó điền địa chỉ factory vào `VITE_FACTORY_ADDRESS`.

Triển khai lên mainnet là việc bạn tự thực hiện bằng ví của mình sau khi kiểm toán độc lập. Repo này chỉ cấu hình sẵn Arc Testnet.

### Lệnh

| Lệnh | Việc làm |
| --- | --- |
| `bun run dev` | Chạy giao diện ở cổng 5173 |
| `bun run check` | Lint và typecheck |
| `bun run contracts:build` | Biên dịch hợp đồng |
| `bun run contracts:test` | Chạy test Foundry |

## Mô hình tin cậy

- Ban tổ chức chốt danh sách người có mặt. Người đã check-in được bảo vệ bằng biên lai chữ ký của ví lễ tân trong 48 giờ sau khi chốt.
- Chế độ "bù chi phí ban tổ chức" yêu cầu tin tưởng ban tổ chức. Hai chế độ "chia cho người đến" và "quỹ từ thiện" giảm tối đa rủi ro này.
- Hợp đồng chưa qua kiểm toán độc lập. Hãy kiểm toán trước khi dùng với tiền thật.

## Giấy phép

MIT
