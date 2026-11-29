-- Import the six sample articles into knowledge_articles as PUBLISHED (cloud project, SQL Editor).
-- Run ONE block at a time, about a minute apart: each insert fires the kb_sync webhook, and the
-- oops-kb-sync Lambda runs at most 2 at once (extra calls get 429 and the webhook does not retry).
-- After each block: aws logs tail /aws/lambda/oops-kb-sync --since 5m ... must show "event": "published".
-- The first line of each body says the content is not confirmed by the studio: edit it in the admin page
-- (or delete that line) once the owner has checked the article. The slug comes from the title.

-- 1/6  Thuê phòng tập theo giờ  ->  published/thue-phong-tap-theo-gio.md
insert into public.knowledge_articles (title, category, body, status)
values ($t$Thuê phòng tập theo giờ$t$, 'policy', $b$_Nội dung mẫu, chưa được studio xác nhận._

Khách có thể thuê phòng tập của Oops! Dance Studio theo giờ để tự tập, tập nhóm hoặc quay video.

## Cách đặt phòng
1. Đăng nhập trên web Oops.
2. Ở trang chủ, chọn ngày và khoảng giờ để tìm phòng còn trống.
3. Chọn phòng và giờ. Giờ bắt đầu và kết thúc theo mốc nửa tiếng (ví dụ 18:00, 18:30).
4. Giá được hệ thống tính tự động theo phòng và số giờ, và hiện ra trước khi xác nhận.
5. Gửi yêu cầu. Booking ở trạng thái "Chờ xác nhận" cho đến khi nhân viên duyệt.

## Đặt cọc
- Sau khi đặt, khách chuyển khoản cọc 50% giá thuê. Nội dung chuyển khoản ghi theo hướng dẫn hiện trong app.
- Booking được giữ chỗ sau khi studio xác nhận đã nhận cọc.
- Phần còn lại thanh toán khi đến tập.

## Hủy phòng
- Khách tự hủy booking trong mục "Booking của tôi".
- Số tiền được hoàn phụ thuộc vào việc hủy sớm bao lâu trước giờ bắt đầu. Chính sách hoàn tiền hiện tại và số tiền hoàn cụ thể luôn hiện trong app trước khi khách bấm xác nhận hủy.
- Booking chưa được studio duyệt thì hủy được hoàn toàn bộ.

## Lưu ý khi dùng phòng
- Đến đúng giờ đã đặt. Hết giờ vui lòng trả phòng đúng giờ để nhóm sau vào tập.
- Muốn tập thêm giờ thì hỏi nhân viên xem phòng còn trống không.$b$, 'published');

-- 2/6  Đăng ký lớp học nhảy  ->  published/dang-ky-lop-hoc-nhay.md
insert into public.knowledge_articles (title, category, body, status)
values ($t$Đăng ký lớp học nhảy$t$, 'class', $b$_Nội dung mẫu, chưa được studio xác nhận._

## Cách đăng ký
1. Đăng nhập trên web Oops và vào trang Lớp học.
2. Chọn lớp muốn học và bấm gửi yêu cầu tham gia.
3. Chọn học từ khóa đang chạy (đóng học phí cho các buổi còn lại) hoặc từ khóa tiếp theo. Có thể ghi chú thêm cho studio.
4. Nhân viên sẽ duyệt hoặc từ chối yêu cầu. Khách chưa được thêm vào lớp cho đến khi được duyệt.

Mỗi lớp chỉ gửi được một yêu cầu đang chờ, và tối đa 3 yêu cầu chờ cùng lúc. Khách có thể rút lại yêu cầu khi nó còn đang chờ.

## Học phí
- Học phí tính theo khóa. Giá từng lớp hiện trên trang Lớp học.
- Thanh toán bằng chuyển khoản. Nội dung chuyển khoản ghi theo mã hiện trong app để hệ thống tự nhận.

## Học thử
- Học viên mới được học thử 1 buổi miễn phí ở lớp trình độ cơ bản. Liên hệ studio qua chat để đặt buổi học thử.

## Nghỉ học
- Nghỉ buổi nào vui lòng báo trước qua chat hỗ trợ.
- Buổi nghỉ không được hoàn học phí, nhưng có thể học bù ở lớp cùng trình độ trong cùng khóa nếu lớp còn chỗ.$b$, 'published');

-- 3/6  Chọn lớp phù hợp cho người mới  ->  published/chon-lop-phu-hop-cho-nguoi-moi.md
insert into public.knowledge_articles (title, category, body, status)
values ($t$Chọn lớp phù hợp cho người mới$t$, 'class', $b$_Nội dung mẫu, chưa được studio xác nhận._

Người chưa từng học nhảy nên bắt đầu ở lớp có trình độ cơ bản. Trình độ của từng lớp hiện trên trang Lớp học.

## Các phong cách
- **K-pop Dance**: nhảy theo vũ đạo các bài K-pop nổi tiếng. Hợp với người mới vì động tác được chia nhỏ và nhạc quen thuộc.
- **Girlstyle**: phong cách nữ tính, chú trọng biểu cảm, dáng và độ mềm. Không bắt buộc là nữ.
- **Trending**: các điệu nhảy đang thịnh hành trên mạng xã hội. Bài ngắn, học nhanh, hợp để quay video.
- **Choreo**: học một bài biên đạo hoàn chỉnh mỗi tuần hoặc mỗi vài tuần. Hợp với người đã nắm cơ bản.

## Gợi ý
- Mới bắt đầu, muốn vui và dễ theo: K-pop Dance hoặc Trending trình độ cơ bản.
- Muốn cải thiện dáng và biểu cảm: Girlstyle.
- Đã học 3 tháng trở lên: thử Choreo.
- Chưa chắc chọn lớp nào: đăng ký học thử 1 buổi hoặc hỏi nhân viên qua chat.$b$, 'published');

-- 4/6  Cần chuẩn bị gì khi đi tập  ->  published/can-chuan-bi-gi-khi-di-tap.md
insert into public.knowledge_articles (title, category, body, status)
values ($t$Cần chuẩn bị gì khi đi tập$t$, 'faq', $b$_Nội dung mẫu, chưa được studio xác nhận._

- **Trang phục**: quần áo thoải mái, dễ vận động. Tránh quần jean và váy bó.
- **Giày**: giày thể thao sạch, đế mềm, chỉ dùng trong nhà. Không đi giày đã đi ngoài đường lên sàn tập.
- **Nước uống**: mang theo bình nước. Studio có máy lọc nước miễn phí.
- **Khăn lau mồ hôi**: nên mang theo.
- **Tủ đồ**: có tủ để đồ miễn phí. Mang theo ổ khóa nếu muốn khóa tủ. Studio không chịu trách nhiệm với đồ có giá trị để ngoài tủ.
- **Phòng thay đồ**: có phòng thay đồ riêng cho nam và nữ.$b$, 'published');

-- 5/6  Nội quy studio  ->  published/noi-quy-studio.md
insert into public.knowledge_articles (title, category, body, status)
values ($t$Nội quy studio$t$, 'house_rules', $b$_Nội dung mẫu, chưa được studio xác nhận._

- Đến trước giờ học hoặc giờ thuê phòng khoảng 10 phút để thay đồ và khởi động.
- Đến muộn quá 15 phút vui lòng vào lớp nhẹ nhàng và tự khởi động trước khi tập cùng lớp.
- Không ăn uống trong phòng tập, trừ nước lọc.
- Giữ gìn gương, loa và sàn tập. Hư hỏng do sử dụng sai cách sẽ phải bồi thường.
- Quay video trong lớp: được quay để tự luyện tập. Đăng video có mặt học viên khác lên mạng cần xin phép họ trước.
- Không hút thuốc trong khu vực studio.
- Giữ trật tự ở hành lang để không ảnh hưởng các phòng đang tập.$b$, 'published');

-- 6/6  Liên hệ, hỗ trợ và gửi xe  ->  published/lien-he-ho-tro-va-gui-xe.md
insert into public.knowledge_articles (title, category, body, status)
values ($t$Liên hệ, hỗ trợ và gửi xe$t$, 'faq', $b$_Nội dung mẫu, chưa được studio xác nhận._

## Chat hỗ trợ
- Khách đã đăng nhập nhắn tin cho studio qua bong bóng chat ở mọi trang của web Oops.
- Nhân viên trả lời trong giờ hỗ trợ. Giờ hỗ trợ hiện trong khung chat.
- Ngoài giờ hỗ trợ, trợ lý AI có thể trả lời các câu hỏi thường gặp. Việc cần nhân viên xử lý sẽ được tiếp tục vào sáng hôm sau.

## Địa chỉ
- Địa chỉ của từng cơ sở và phòng tập hiện trên trang Lớp học và khi đặt phòng.

## Gửi xe
- Có chỗ gửi xe máy miễn phí ngay trước tòa nhà.
- Ô tô gửi ở bãi đỗ công cộng gần đó, phí theo quy định của bãi.$b$, 'published');
