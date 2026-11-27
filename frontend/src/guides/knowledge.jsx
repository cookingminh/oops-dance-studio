import { ExControls, ExList } from '@/ui/guide/GuideExamples';

// The AI knowledge page (admin and staff), the list and the editor alike: drafts and published articles, changing a
// published one, what belongs in an article (general know-how; prices, times, free rooms and the cancellation policy
// the assistant reads from the app itself), writing for the assistant, and the text that isn't saved yet.
export default {
    id: 'admin-knowledge',
    build: ({ t }) => {
        const edited = t('Edited by {name} · {time}', { name: 'Minh Hoàng', time: t('just now') });
        const published = { label: t('Published'), tone: 'good' };
        const article = { label: t('Article'), tone: 'good' };
        const fromApp = { label: t('From the app'), tone: 'live' };
        const good = { label: t('Write it like this'), tone: 'good' };
        const vague = { label: t('Not like this'), tone: 'late' };

        return {
            id: 'admin-knowledge',
            title: t('AI knowledge'),
            intro: t('The know-how the AI assistant uses for customers’ general questions: which class to take, what to bring, house rules. It only reads published articles, and the articles themselves never show on the website.'),
            sections: [
                {
                    id: 'status',
                    title: t('Drafts and published articles'),
                    body: t('A draft stays with the team: the assistant doesn’t read it, so take your time. Press Publish when it’s right, and from then on the assistant uses it to answer customers.'),
                    example: (
                        <ExList
                            rows={[
                                { id: 'a', title: t('Which class for a beginner?'), sub: edited, tag: published },
                                { id: 'b', title: t('House rules'), sub: edited, tag: { label: t('In draft'), tone: 'muted' } },
                            ]}
                            callout={t('The assistant reads the first one. The second is still a draft, so only the team sees it.')}
                        />
                    ),
                },
                {
                    id: 'published',
                    title: t('Changing a published article'),
                    body: t('A published article has no separate copy: Save changes replaces the text the assistant uses. For a bigger rewrite, press Unpublish first so the assistant doesn’t use a half-finished text, and publish it again when it’s done.'),
                    example: (
                        <ExControls
                            items={[{ label: t('Delete') }, { label: t('Unpublish'), on: true }, { label: t('Save changes') }]}
                            callout={t('Unpublish takes it away from the assistant; what you typed stays in the form.')}
                        />
                    ),
                    tip: t('Delete takes it away from the assistant too, and can’t be undone.'),
                },
                {
                    id: 'what',
                    title: t('What goes in an article'),
                    body: t('Articles answer the general questions the app has no data for: which class suits a beginner, what to bring, house rules, parking, how a trial class works. Prices, class times, free rooms and the cancellation policy are already in the app, and the assistant reads them from there, so they’re always right. Leave them out of articles: a number copied here goes out of date.'),
                    example: (
                        <ExList
                            rows={[
                                { id: 'beginner', title: t('Which class for a beginner?'), sub: t('Write an article'), tag: article },
                                { id: 'parking', title: t('Can I park my motorbike?'), sub: t('Write an article'), tag: article },
                                { id: 'price', title: t('How much is the K-pop Dance class?'), sub: t('Class prices and times, on Classes'), tag: fromApp },
                                { id: 'rooms', title: t('Is a room free on Saturday evening?'), sub: t('Free rooms, from the bookings'), tag: fromApp },
                                { id: 'refund', title: t('How much back if I cancel?'), sub: t('The cancellation policy, on Bookings'), tag: fromApp },
                            ]}
                            callout={t('Questions marked “From the app” need no article: the assistant looks the answer up itself.')}
                        />
                    ),
                    tip: t('A price or the cancellation policy changes? Change it in the app: room prices and the cancellation policy on Bookings, class prices and times on Classes. The assistant reads the new numbers from there.'),
                },
                {
                    id: 'writing',
                    title: t('Writing for the assistant'),
                    body: t('One topic per article, in short sentences that say exactly what’s true. Customers read what the assistant answers, so leave out anything private or internal.'),
                    example: (
                        <ExList
                            rows={[
                                { id: 'class', title: t('Never danced before? Start with a Basic class.'), tag: good },
                                { id: 'class-vague', title: t('Any class is fine.'), tag: vague },
                                { id: 'shoes', title: t('Bring indoor shoes with clean soles; outdoor shoes stay at the door.'), tag: good },
                                { id: 'shoes-vague', title: t('Dress appropriately.'), tag: vague },
                            ]}
                        />
                    ),
                    tip: t('Starting from nothing? Pick a template while the text is empty and fill in its highlighted blanks. Text pasted from a .md file or VS Code keeps its headings, lists and tables.'),
                },
                {
                    id: 'unsaved',
                    title: t('Nothing typed is lost'),
                    body: t('Until you save, what you type is kept on this device. Leave the page and come back: it asks whether to carry on. In the list, the article is marked so you can find it.'),
                    example: (
                        <ExList
                            rows={[
                                { id: 'u', title: t('Is the trial class free?'), sub: t('Only on this device · {time}', { time: t('just now') }), tag: { label: t('Unsaved draft'), tone: 'pending' } },
                                { id: 'v', title: t('Which class for a beginner?'), sub: t('Unsaved changes on this device'), tag: published },
                            ]}
                            callout={t('Press an unsaved draft to carry on where you left off.')}
                        />
                    ),
                    tip: t('Only this browser keeps it: on another device or browser, the text isn’t there.'),
                },
            ],
            outro: t('Press (?) at the top any time to see this again.'),
        };
    },
};
